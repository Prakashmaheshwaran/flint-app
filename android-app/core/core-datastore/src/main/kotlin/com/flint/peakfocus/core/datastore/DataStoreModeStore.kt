package com.flint.peakfocus.core.datastore

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import com.flint.peakfocus.core.mode.Mode
import com.flint.peakfocus.core.mode.ModeError
import com.flint.peakfocus.core.mode.ModeProtectedApps
import com.flint.peakfocus.core.mode.ModeValidation
import com.flint.peakfocus.core.model.StorageState
import kotlinx.coroutines.flow.Flow

/**
 * DataStore-backed [ModeStore].
 *
 * The protected floor combines the app package, the static safety floor, the product's essential
 * surfaces, and the runtime surfaces supplied by the Android caller. Runtime surfaces are required:
 * a device's default dialer, home app, or uninstaller can be any package, so validating against the
 * static floor alone would accept apps that enforcement refuses to shield.
 */
class DataStoreModeStore(
    private val dataStore: DataStore<Preferences>,
    selfPackage: String,
    runtimeSurfaces: Set<String>,
) : ModeStore {

    private val protectedPackages = ModeProtectedApps.floor(selfPackage, runtimeSurfaces)

    override val modesState: Flow<StorageState<List<Mode>>> =
        dataStore.data.storageStates { it.modes() }

    override val modes: Flow<List<Mode>> = modesState.readyValues()

    override suspend fun upsert(mode: Mode): ModeError? {
        val error = ModeValidation.validate(mode, protectedPackages)
        if (error != null) return error
        dataStore.edit { prefs ->
            val encoded = PrefsCodec.encodeModes(prefs.modes().filterNot { it.id == mode.id } + mode)
            StrictPrefsCodec.modes(encoded)
            prefs[PrefsKeys.MODES] = encoded
        }
        return null
    }

    override suspend fun delete(modeId: String): Boolean {
        var removed = false
        dataStore.edit { prefs ->
            val current = prefs.modes()
            val target = current.firstOrNull { it.id == modeId } ?: return@edit
            if (!target.canDelete) return@edit
            val encoded = PrefsCodec.encodeModes(current.filterNot { it.id == modeId })
            StrictPrefsCodec.modes(encoded)
            prefs[PrefsKeys.MODES] = encoded
            removed = true
        }
        return removed
    }
}

private fun Preferences.modes(): List<Mode> =
    StrictPrefsCodec.modes(StrictPrefsCodec.string(this, PrefsKeys.MODES).orEmpty())
