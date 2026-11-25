package com.flint.peakfocus.core.datastore

import com.flint.peakfocus.core.mode.Mode
import com.flint.peakfocus.core.mode.ModeError
import com.flint.peakfocus.core.model.StorageState
import kotlinx.coroutines.flow.Flow

/**
 * Observable persistence for [Mode]s. Obtain via [FlintPreferences.modes] or inject an
 * [InMemoryModeStore] in tests and previews.
 *
 * Writes are validated before they reach storage. A rejected mode returns a [ModeError] and leaves
 * the stored list unchanged, so a caller can correct the input without risking partial state.
 */
interface ModeStore {

    val modesState: Flow<StorageState<List<Mode>>> get() = modes.withReadiness()

    /** All stored modes, re-emitted on every change. */
    val modes: Flow<List<Mode>>

    /** Insert [mode], or replace the existing mode with the same id. */
    suspend fun upsert(mode: Mode): ModeError?

    /** Remove a custom mode. Built-ins keep their identity and are never removed. */
    suspend fun delete(modeId: String): Boolean
}
