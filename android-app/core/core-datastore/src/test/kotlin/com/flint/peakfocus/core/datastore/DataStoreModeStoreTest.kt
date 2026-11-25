package com.flint.peakfocus.core.datastore

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import com.flint.peakfocus.core.mode.Mode
import com.flint.peakfocus.core.mode.ModeBreakLevel
import com.flint.peakfocus.core.mode.ModeError
import com.flint.peakfocus.core.mode.ModeGlyph
import com.flint.peakfocus.core.mode.ModeKind
import com.flint.peakfocus.core.mode.ModeSeed
import com.flint.peakfocus.core.model.AppRef
import com.flint.peakfocus.core.model.BlockTargets
import com.flint.peakfocus.core.model.StorageFailure
import com.flint.peakfocus.core.model.StorageState
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DataStoreModeStoreTest {

    private class FakePreferencesDataStore : DataStore<Preferences> {
        private val state = MutableStateFlow(emptyPreferences())
        private val mutex = Mutex()
        override val data: Flow<Preferences> = state
        override suspend fun updateData(transform: suspend (t: Preferences) -> Preferences): Preferences =
            mutex.withLock {
                val next = transform(state.value)
                state.value = next
                next
            }
    }

    private val dataStore = FakePreferencesDataStore()
    private val store = DataStoreModeStore(
        dataStore,
        selfPackage = "com.flint.peakfocus",
        runtimeSurfaces = emptySet(),
    )

    private fun mode(
        id: String = "mode_custom",
        name: String = "Deep work",
        apps: Set<AppRef> = setOf(AppRef("com.example.app")),
        durationMinutes: Int = 45,
        kind: ModeKind = ModeKind.CUSTOM,
        templateId: String? = null,
    ) = Mode(
        id = id,
        name = name,
        glyph = ModeGlyph.CUSTOM,
        targets = BlockTargets(apps = apps),
        durationMinutes = durationMinutes,
        breakLevel = ModeBreakLevel.EASY,
        kind = kind,
        templateId = templateId,
    )

    @Test
    fun `upsert persists and replaces by id`() = runBlocking {
        assertNull(store.upsert(mode(name = "First")))
        assertNull(store.upsert(mode(name = "Second")))

        val stored = store.modes.first()
        assertEquals(1, stored.size)
        assertEquals("Second", stored.single().name)
    }

    @Test
    fun `an invalid duration is rejected without writing`() = runBlocking {
        assertEquals(ModeError.DURATION_STEP, store.upsert(mode(durationMinutes = 7)))

        assertTrue(store.modes.first().isEmpty())
    }

    @Test
    fun `a protected package is rejected without writing`() = runBlocking {
        val error = store.upsert(mode(apps = setOf(AppRef("com.android.dialer"))))

        assertEquals(ModeError.PACKAGE_PROTECTED, error)
        assertTrue(store.modes.first().isEmpty())
    }

    @Test
    fun `a runtime protected package is rejected without writing`() = runBlocking {
        val runtimeStore = DataStoreModeStore(
            dataStore,
            selfPackage = "com.flint.peakfocus",
            runtimeSurfaces = setOf("com.oem.dialer"),
        )

        val error = runtimeStore.upsert(mode(apps = setOf(AppRef("com.oem.dialer"))))

        assertEquals(ModeError.PACKAGE_PROTECTED, error)
        assertTrue(runtimeStore.modes.first().isEmpty())
    }

    @Test
    fun `a built-in mode cannot be deleted`() = runBlocking {
        val builtIn = ModeSeed.missing(emptyList()).first()
        assertNull(store.upsert(builtIn))

        assertFalse(store.delete(builtIn.id))
        assertEquals(1, store.modes.first().size)
    }

    @Test
    fun `a custom mode can be deleted`() = runBlocking {
        store.upsert(mode())
        assertTrue(store.delete("mode_custom"))
        assertTrue(store.modes.first().isEmpty())
    }

    @Test
    fun `deleting an absent mode reports false`() = runBlocking {
        assertFalse(store.delete("missing"))
    }

    @Test
    fun `a corrupt stored value surfaces as unavailable`() = runBlocking {
        dataStore.updateData { prefs ->
            prefs.toMutablePreferences().apply { this[PrefsKeys.MODES] = "not a mode" }
        }

        val state = store.modesState.first { it is StorageState.Unavailable }

        assertEquals(
            StorageState.Unavailable(StorageFailure.CORRUPT),
            state,
        )
    }

    @Test
    fun `modes are isolated from groups`() = runBlocking {
        store.upsert(mode())

        assertEquals(1, store.modes.first().size)
        assertEquals(0, DataStoreGroupsStore(dataStore).groups.first().size)
    }
}
