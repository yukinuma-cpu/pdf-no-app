package jp.pdfnoapp.app

import jp.pdfnoapp.app.RecoveryAction.CLEAR
import jp.pdfnoapp.app.RecoveryAction.NEEDS_REVIEW
import jp.pdfnoapp.app.RecoveryAction.RESTORE
import jp.pdfnoapp.app.RecoveryContent.BACKUP_PREFIX
import jp.pdfnoapp.app.RecoveryContent.CANDIDATE
import jp.pdfnoapp.app.RecoveryContent.CANDIDATE_PREFIX
import jp.pdfnoapp.app.RecoveryContent.MISMATCH
import jp.pdfnoapp.app.RecoveryContent.ORIGINAL
import jp.pdfnoapp.app.RecoveryContent.READ_FAILED
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class WriteBackRecoveryTest {
    @Test
    fun inactiveJournalsClearWithoutReadingTheProvider() {
        for (state in listOf(WriteState.prepared, WriteState.complete)) {
            assertFalse(state.requiresContent)
            assertDecisions(state, RecoveryContent.entries.associateWith { CLEAR })
        }
    }

    @Test
    fun activeJournalsOnlyRestoreRecognizedPrefixes() {
        val writing = mapOf(
            ORIGINAL to CLEAR,
            CANDIDATE to CLEAR,
            CANDIDATE_PREFIX to RESTORE,
            BACKUP_PREFIX to NEEDS_REVIEW,
            MISMATCH to NEEDS_REVIEW,
            READ_FAILED to NEEDS_REVIEW,
        )
        assertDecisions(WriteState.writing, writing)
        assertDecisions(WriteState.restoring, writing + (BACKUP_PREFIX to RESTORE))
    }

    @Test
    fun verificationOnlyClearsWhenTheExpectedVersionIsReadable() {
        val review = RecoveryContent.entries.associateWith { NEEDS_REVIEW }
        assertDecisions(WriteState.verifying, review + (CANDIDATE to CLEAR))
        assertDecisions(WriteState.verifyingRestore, review + (ORIGINAL to CLEAR))
    }

    private fun assertDecisions(state: WriteState, expected: Map<RecoveryContent, RecoveryAction>) {
        for (content in RecoveryContent.entries) {
            assertEquals("$state / $content", expected.getValue(content), recoveryAction(state, content))
        }
    }
}
