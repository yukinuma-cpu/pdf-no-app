package jp.pdfnoapp.app

internal enum class WriteState(val requiresContent: Boolean = true) {
    prepared(false), writing, restoring, verifying, verifyingRestore, complete(false),
}

internal enum class RecoveryContent {
    ORIGINAL, CANDIDATE, CANDIDATE_PREFIX, BACKUP_PREFIX, MISMATCH, READ_FAILED,
}

internal enum class RecoveryAction { CLEAR, RESTORE, NEEDS_REVIEW }

internal fun recoveryAction(
    state: WriteState,
    current: RecoveryContent,
): RecoveryAction {
    if (!state.requiresContent) return RecoveryAction.CLEAR
    return when {
        state == WriteState.verifying ->
            if (current == RecoveryContent.CANDIDATE) RecoveryAction.CLEAR else RecoveryAction.NEEDS_REVIEW
        state == WriteState.verifyingRestore ->
            if (current == RecoveryContent.ORIGINAL) RecoveryAction.CLEAR else RecoveryAction.NEEDS_REVIEW
        current == RecoveryContent.ORIGINAL || current == RecoveryContent.CANDIDATE ->
            RecoveryAction.CLEAR
        current == RecoveryContent.CANDIDATE_PREFIX ||
            (state == WriteState.restoring && current == RecoveryContent.BACKUP_PREFIX) ->
            RecoveryAction.RESTORE
        else -> RecoveryAction.NEEDS_REVIEW
    }
}
