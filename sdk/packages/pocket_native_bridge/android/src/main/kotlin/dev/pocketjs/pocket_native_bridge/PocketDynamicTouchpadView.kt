package dev.pocketjs.pocket_native_bridge

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.SystemClock
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs

internal fun parseHexColorOrDefault(raw: Any?, fallback: Int): Int {
    val text = (raw as? String)?.trim()?.removePrefix("#") ?: return fallback
    if (text.length != 6 && text.length != 8) return fallback
    return try {
        val parsed = text.toLong(16).toInt()
        if (text.length == 6) (0xFF000000.toInt() or parsed) else parsed
    } catch (_: NumberFormatException) {
        fallback
    }
}

internal class PocketDynamicTouchpadSurface(
    context: Context,
    private val state: () -> NativeControlState,
    private val emit: (TouchEvent) -> Unit,
    private val emitAction: (String) -> Unit,
) : View(context) {
    private val density = resources.displayMetrics.density.coerceAtLeast(0.1f)
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop
    private val tapMaxDurationMs = 300L
    private var activeSystemPointerId = MotionEvent.INVALID_POINTER_ID
    private var sequence = 0L
    private var activeSequence = 0L
    private var activeGeneration = 0L
    private var downX = 0f
    private var downY = 0f
    private var lastX = 0f
    private var lastY = 0f
    private var downTime = 0L
    private var moved = false
    private var multiTouchBlocked = false
    private var startedPaused = false
    private var didEmitDown = false

    init {
        isFocusable = true
        isClickable = true
        setWillNotDraw(false)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (activeSystemPointerId != MotionEvent.INVALID_POINTER_ID) cancelActive()
                multiTouchBlocked = false
                activeSystemPointerId = event.getPointerId(0)
                activeSequence = ++sequence
                activeGeneration = state().bridgeGeneration
                downX = event.x
                downY = event.y
                lastX = downX
                lastY = downY
                downTime = event.eventTime
                moved = false
                startedPaused = state().paused
                didEmitDown = !startedPaused
                if (didEmitDown) {
                    emit(TouchEvent.Down(activeSequence, activeGeneration, event.eventTime))
                }
                invalidate()
                return true
            }

            MotionEvent.ACTION_MOVE -> {
                if (multiTouchBlocked) return true
                val index = event.findPointerIndex(activeSystemPointerId)
                if (index < 0) return true
                val x = event.getX(index)
                val y = event.getY(index)
                if (abs(x - downX) + abs(y - downY) > touchSlop) moved = true
                val dx = (x - lastX) / density
                val dy = (y - lastY) / density
                if (didEmitDown && !state().paused && (dx != 0f || dy != 0f)) {
                    emit(
                        TouchEvent.Move(
                            dx.toDouble(),
                            dy.toDouble(),
                            activeSequence,
                            activeGeneration,
                            event.eventTime,
                        ),
                    )
                }
                lastX = x
                lastY = y
                invalidate()
                return true
            }

            MotionEvent.ACTION_UP -> {
                if (multiTouchBlocked) {
                    multiTouchBlocked = false
                    cancelActive()
                } else {
                    finishTouch(cancelled = false, eventTime = event.eventTime)
                }
                performClick()
                return true
            }

            MotionEvent.ACTION_CANCEL -> {
                finishTouch(cancelled = true, eventTime = event.eventTime)
                return true
            }

            MotionEvent.ACTION_POINTER_DOWN -> {
                multiTouchBlocked = true
                cancelActive()
                invalidate()
                return true
            }

            MotionEvent.ACTION_POINTER_UP -> {
                multiTouchBlocked = true
                return true
            }
        }
        return true
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }

    override fun onDetachedFromWindow() {
        cancelActive()
        super.onDetachedFromWindow()
    }

    private fun finishTouch(cancelled: Boolean, eventTime: Long) {
        if (activeSystemPointerId == MotionEvent.INVALID_POINTER_ID) return
        if (startedPaused) {
            if (!cancelled && !moved && eventTime - downTime <= tapMaxDurationMs) {
                emitAction("resume")
            }
        } else if (cancelled || state().paused) {
            emit(TouchEvent.Cancel(activeSequence, activeGeneration, eventTime))
        } else {
            emit(TouchEvent.Up(activeSequence, activeGeneration, eventTime))
        }
        activeSystemPointerId = MotionEvent.INVALID_POINTER_ID
        moved = false
        startedPaused = false
        didEmitDown = false
        invalidate()
    }

    private fun cancelActive() {
        if (activeSystemPointerId == MotionEvent.INVALID_POINTER_ID) return
        if (didEmitDown) {
            emit(TouchEvent.Cancel(activeSequence, activeGeneration, SystemClock.uptimeMillis()))
        }
        activeSystemPointerId = MotionEvent.INVALID_POINTER_ID
        moved = false
        startedPaused = false
        didEmitDown = false
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        val radius = 12f * density
        val panelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = LinearGradient(
                0f,
                0f,
                w,
                h,
                0xFF290866.toInt(),
                0xFF19123F.toInt(),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawRoundRect(RectF(0f, 0f, w, h), radius, radius, panelPaint)

        val currentState = state()
        val accent = parseHexColorOrDefault(currentState.phoneSpec?.get("accentHex"), 0x8C6B76F1.toInt())
        val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = density
            color = accent
        }
        canvas.drawRoundRect(
            RectF(density, density, w - density, h - density),
            radius,
            radius,
            borderPaint,
        )

        val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            textSize = 20f * density
            color = Color.WHITE
        }
        val title = when {
            currentState.statusMessage != null -> currentState.specString("alertTitle", "Confirm Action")
            currentState.paused -> currentState.specString("pausedTitle", "Tap to Resume")
            else -> currentState.specString("touchpadTitle", "Touch Anywhere")
        }
        drawCenteredText(canvas, title, w / 2f, 40f * density, textPaint)

        textPaint.textSize = 15f * density
        textPaint.typeface = Typeface.create(Typeface.DEFAULT, Typeface.NORMAL)
        textPaint.color = if (currentState.statusMessage != null) 0xFFFFA1B5.toInt() else 0xA6FFFFFF.toInt()
        val subtitle = currentState.statusMessage ?: if (currentState.paused) {
            currentState.specString("pausedSubtitle", "Interaction paused")
        } else {
            currentState.specString("touchpadSubtitle", "Move cursor on glasses")
        }
        drawCenteredText(canvas, subtitle, w / 2f, 72f * density, textPaint)

        textPaint.textSize = 12f * density
        textPaint.color = 0xFFC5AEDF.toInt()
        val hint = currentState.specString("touchpadHint", "Lift to pause · Slide to move")
        drawCenteredText(canvas, hint, w / 2f, maxOf(104f * density, h - 26f * density), textPaint)
    }

    private fun drawCenteredText(canvas: Canvas, text: String, x: Float, y: Float, paint: Paint) {
        val metrics = paint.fontMetrics
        val baseline = y - (metrics.ascent + metrics.descent) / 2f
        canvas.drawText(text, x, baseline, paint)
    }
}

internal class PocketDynamicTouchpadLayout(
    context: Context,
    state: () -> NativeControlState,
    emit: (TouchEvent) -> Unit,
    private val emitAction: (NativeControlAction) -> Unit,
    private val onStopRequest: (() -> Unit)? = null,
) : LinearLayout(context) {
    private val density = resources.displayMetrics.density.coerceAtLeast(0.1f)
    private var controlState = state()
    private var actionSequence = 0L
    private val titleView: TextView
    private val statusLabel: TextView
    private val touchpad: PocketDynamicTouchpadSurface
    private val actionBar: LinearLayout

    init {
        orientation = VERTICAL
        val hInset = (20f * density).toInt()
        val topInset = (10f * density).toInt()
        setPadding(hInset, topInset, hInset, (12f * density).toInt())
        background = GradientDrawable(
            GradientDrawable.Orientation.TOP_BOTTOM,
            intArrayOf(0xFF180638.toInt(), 0xFF0D0A20.toInt()),
        )

        setOnApplyWindowInsetsListener { _, insets ->
            val (safeTop, safeBottom) = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val sys = insets.getInsets(android.view.WindowInsets.Type.systemBars())
                val cutout = insets.getInsets(android.view.WindowInsets.Type.displayCutout())
                maxOf(sys.top, cutout.top) to sys.bottom
            } else {
                @Suppress("DEPRECATION")
                val top = insets.systemWindowInsetTop
                @Suppress("DEPRECATION")
                val bottom = insets.systemWindowInsetBottom
                top to bottom
            }
            setPadding(hInset, topInset + safeTop, hInset, safeBottom + (12f * density).toInt())
            insets
        }

        val header = FrameLayout(context)
        addView(header, LayoutParams(LayoutParams.MATCH_PARENT, (36f * density).toInt()))

        val backBtn = TextView(context).apply {
            text = "<"
            textSize = 18f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            setOnClickListener { action("back") }
        }
        header.addView(backBtn, FrameLayout.LayoutParams((40f * density).toInt(), LayoutParams.MATCH_PARENT, Gravity.START))

        titleView = TextView(context).apply {
            textSize = 18f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
        }
        header.addView(titleView, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))

        val helpBtn = TextView(context).apply {
            text = "?"
            textSize = 16f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            setOnClickListener { action("help") }
        }
        header.addView(helpBtn, FrameLayout.LayoutParams((40f * density).toInt(), LayoutParams.MATCH_PARENT, Gravity.END))

        statusLabel = TextView(context).apply {
            textSize = 14f
            gravity = Gravity.CENTER
            background = GradientDrawable(
                GradientDrawable.Orientation.LEFT_RIGHT,
                intArrayOf(0x0011022B, 0x335909EB, 0x0011022B),
            ).apply { cornerRadius = 8f * density }
        }
        addView(
            statusLabel,
            LayoutParams(LayoutParams.MATCH_PARENT, (34f * density).toInt()).apply {
                topMargin = (12f * density).toInt()
            },
        )

        touchpad = PocketDynamicTouchpadSurface(
            context = context,
            state = { controlState },
            emit = emit,
            emitAction = { action(it) },
        )
        addView(
            touchpad,
            LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f).apply {
                topMargin = (12f * density).toInt()
            },
        )

        actionBar = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER
        }
        addView(
            actionBar,
            LayoutParams(LayoutParams.MATCH_PARENT, (42f * density).toInt()).apply {
                topMargin = (12f * density).toInt()
            },
        )

        updateControlState(controlState)
    }

    fun updateControlState(newState: NativeControlState) {
        controlState = newState
        titleView.text = newState.specString("title", "Glasses Remote")
        val connectedText = newState.specString("statusConnected", "Glasses Connected · Ready")
        val pausedText = newState.specString("statusPaused", "Paused · Tap to Resume")
        val disconnectedText = newState.specString("statusDisconnected", "Glasses Disconnected")
        statusLabel.text = newState.statusMessage
            ?: if (newState.paused) pausedText else if (newState.connected) connectedText else disconnectedText
        statusLabel.setTextColor(
            if (newState.statusMessage != null || newState.paused) 0xFFFFA1B5.toInt()
            else 0xFF63EBB6.toInt(),
        )
        rebuildActions(newState.specActions())
        touchpad.invalidate()
    }

    private fun rebuildActions(actions: List<Pair<String, String>>) {
        actionBar.removeAllViews()
        val accent = parseHexColorOrDefault(controlState.phoneSpec?.get("accentHex"), 0xA66B76F1.toInt())
        actions.forEachIndexed { index, (id, label) ->
            val btn = Button(context).apply {
                text = label
                isAllCaps = false
                textSize = 13f
                setTextColor(Color.WHITE)
                background = GradientDrawable().apply {
                    setColor(0x14FFFFFF)
                    cornerRadius = 10f * density
                    setStroke((1f * density).toInt().coerceAtLeast(1), accent)
                }
                setOnClickListener {
                    action(id)
                    if (id == "end" || id == "stop") {
                        onStopRequest?.invoke()
                    }
                }
            }
            val lp = LayoutParams(0, LayoutParams.MATCH_PARENT, 1f).apply {
                if (index > 0) leftMargin = (8f * density).toInt()
            }
            actionBar.addView(btn, lp)
        }
    }

    private fun action(name: String) {
        emitAction(
            NativeControlAction(
                action = name,
                sequenceId = ++actionSequence,
                bridgeGeneration = controlState.bridgeGeneration,
                eventTimeMs = SystemClock.uptimeMillis(),
            ),
        )
    }
}
