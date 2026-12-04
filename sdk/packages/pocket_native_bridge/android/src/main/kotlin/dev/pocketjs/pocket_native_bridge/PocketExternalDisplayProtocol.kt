package dev.pocketjs.pocket_native_bridge

internal const val POCKET_TOUCH_POINTER_ID = 1

internal enum class DisplayState(val wireValue: String) {
    UNAVAILABLE("unavailable"),
    AVAILABLE("available"),
    PRESENTING("presenting"),
    PHONE("phone"),
    UNSUPPORTED("unsupported"),
}

internal data class ExternalDisplayTarget(
    val id: String,
    val name: String,
    val kind: String = "display",
) {
    fun toMap(): Map<String, String> = mapOf(
        "id" to id,
        "name" to name,
        "kind" to kind,
    )
}

internal data class ExternalDisplaySelection(
    val selectedTargetId: String?,
    val activeTargetId: String?,
)

internal fun canSelectExternalDisplayTarget(
    isPresenting: Boolean,
    currentTargetId: String?,
    requestedTargetId: String,
): Boolean = !isPresenting || currentTargetId == requestedTargetId

internal fun reconcileExternalDisplaySelection(
    selectedTargetId: String?,
    activeTargetId: String?,
    targets: List<ExternalDisplayTarget>,
): ExternalDisplaySelection {
    val targetIds = targets.asSequence().map(ExternalDisplayTarget::id).toSet()
    val selected = selectedTargetId?.takeIf(targetIds::contains)
    val active = selected
        ?: activeTargetId?.takeIf(targetIds::contains)
        ?: targets.firstOrNull()?.id
    return ExternalDisplaySelection(
        selectedTargetId = selected,
        activeTargetId = active,
    )
}

internal fun resolveExternalDisplayStartTargetId(
    selectedTargetId: String?,
    activeTargetId: String?,
    targets: List<ExternalDisplayTarget>,
): String? {
    val targetIds = targets.asSequence().map(ExternalDisplayTarget::id).toSet()
    return selectedTargetId?.takeIf(targetIds::contains)
        ?: activeTargetId?.takeIf(targetIds::contains)
        ?: targets.firstOrNull()?.id
}

internal data class ExternalDisplayStatus(
    val state: DisplayState,
    val available: Boolean,
    val presenting: Boolean,
    val targets: List<ExternalDisplayTarget> = emptyList(),
    val selectedTargetId: String? = null,
    val requestId: String? = null,
) {
    fun toMap(): Map<String, Any?> = buildMap {
        put("state", state.wireValue)
        put("available", available)
        put("presenting", presenting)
        put("simulated", false)
        put("targets", targets.map(ExternalDisplayTarget::toMap))
        put("selectedTargetId", selectedTargetId)
        requestId?.let { put("requestId", it) }
    }
}

internal data class NativeControlState(
    val connected: Boolean = true,
    val paused: Boolean = false,
    val bridgeGeneration: Long = 0L,
    val helpOpen: Boolean = false,
    val helpPage: Int = 0,
    val statusMessage: String? = null,
    val phoneSpec: Map<String, Any?>? = null,
) {
    fun specString(key: String, fallback: String): String {
        val raw = phoneSpec?.get(key) as? String
        return if (!raw.isNullOrEmpty()) raw else fallback
    }

    fun specActions(): List<Pair<String, String>> {
        val raw = phoneSpec?.get("actions") as? List<*>
        if (!raw.isNullOrEmpty()) {
            val parsed = raw.mapNotNull { item ->
                val map = item as? Map<*, *> ?: return@mapNotNull null
                val id = map["id"] as? String ?: return@mapNotNull null
                if (id.isEmpty()) return@mapNotNull null
                val label = (map["label"] as? String) ?: id
                id to label
            }
            if (parsed.isNotEmpty()) return parsed
        }
        return listOf(
            (if (paused) "resume" else "pause") to (if (paused) "Resume" else "Pause"),
            "help" to "Help",
            "back" to "Back",
            "end" to "End",
        )
    }

    companion object {
        fun fromMap(value: Any?, previous: NativeControlState): NativeControlState {
            val map = value as? Map<*, *> ?: return previous
            @Suppress("UNCHECKED_CAST")
            val rawSpec = map["phoneSpec"] as? Map<String, Any?>
            return NativeControlState(
                connected = map["connected"] as? Boolean ?: previous.connected,
                paused = map["paused"] as? Boolean ?: previous.paused,
                bridgeGeneration = (map["bridgeGeneration"] as? Number)?.toLong()
                    ?: previous.bridgeGeneration,
                helpOpen = map["helpOpen"] as? Boolean ?: previous.helpOpen,
                helpPage = ((map["helpPage"] as? Number)?.toInt() ?: previous.helpPage).coerceIn(0, 4),
                statusMessage = if (map.containsKey("statusMessage")) {
                    map["statusMessage"] as? String
                } else {
                    previous.statusMessage
                },
                phoneSpec = if (map.containsKey("phoneSpec")) rawSpec else previous.phoneSpec,
            )
        }
    }
}

internal sealed class TouchEvent {
    abstract fun toMap(): Map<String, Any>

    protected fun baseMap(
        action: String,
        sequenceId: Long,
        bridgeGeneration: Long,
        eventTimeMs: Long,
    ): MutableMap<String, Any> = mutableMapOf(
        "type" to "touch",
        "action" to action,
        "pointerId" to POCKET_TOUCH_POINTER_ID,
        "sequenceId" to sequenceId,
        "bridgeGeneration" to bridgeGeneration,
        "eventTimeMs" to eventTimeMs,
    )

    data class Down(
        val sequenceId: Long,
        val bridgeGeneration: Long,
        val eventTimeMs: Long,
    ) : TouchEvent() {
        override fun toMap(): Map<String, Any> = baseMap("down", sequenceId, bridgeGeneration, eventTimeMs)
    }

    data class Move(
        val deltaX: Double,
        val deltaY: Double,
        val sequenceId: Long,
        val bridgeGeneration: Long,
        val eventTimeMs: Long,
    ) : TouchEvent() {
        override fun toMap(): Map<String, Any> = baseMap("move", sequenceId, bridgeGeneration, eventTimeMs).apply {
            put("deltaX", deltaX)
            put("deltaY", deltaY)
        }
    }

    data class Up(
        val sequenceId: Long,
        val bridgeGeneration: Long,
        val eventTimeMs: Long,
    ) : TouchEvent() {
        override fun toMap(): Map<String, Any> = baseMap("up", sequenceId, bridgeGeneration, eventTimeMs)
    }

    data class Cancel(
        val sequenceId: Long,
        val bridgeGeneration: Long,
        val eventTimeMs: Long,
    ) : TouchEvent() {
        override fun toMap(): Map<String, Any> = baseMap("cancel", sequenceId, bridgeGeneration, eventTimeMs)
    }
}

internal data class NativeControlAction(
    val action: String,
    val sequenceId: Long,
    val bridgeGeneration: Long,
    val eventTimeMs: Long,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "type" to "control",
        "action" to action,
        "sequenceId" to sequenceId,
        "bridgeGeneration" to bridgeGeneration,
        "eventTimeMs" to eventTimeMs,
    )
}

internal data class PreviewLifecycleEvent(
    val action: String,
    val bridgeGeneration: Long,
    val eventTimeMs: Long,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "type" to "preview",
        "action" to action,
        "bridgeGeneration" to bridgeGeneration,
        "eventTimeMs" to eventTimeMs,
    )
}
