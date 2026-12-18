package com.neogamelab.neostation

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.os.Build

/**
 * The Android facts Get Apps needs: an installed app's version, and what a
 * downloaded APK is (its package, version and whether its signer matches
 * the installed app's), so an APK that would fail to install, or would
 * replace an app with one from another signer, is caught before the
 * installer opens.
 */
object GetAppsNative {
    private fun signingFlag(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) PackageManager.GET_SIGNING_CERTIFICATES
        else @Suppress("DEPRECATION") PackageManager.GET_SIGNATURES

    private fun code(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
        else @Suppress("DEPRECATION") info.versionCode.toLong()

    private fun signers(info: PackageInfo?): Set<Signature> {
        if (info == null) return emptySet()
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners?.toSet().orEmpty()
        } else {
            @Suppress("DEPRECATION")
            info.signatures?.toSet().orEmpty()
        }
    }

    private fun installedInfo(context: Context, id: String, flags: Int): PackageInfo? = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.packageManager.getPackageInfo(id, PackageManager.PackageInfoFlags.of(flags.toLong()))
        } else {
            @Suppress("DEPRECATION")
            context.packageManager.getPackageInfo(id, flags)
        }
    }.getOrNull()

    /** The installed app's version name and code, or null when it isn't installed. */
    fun packageInfo(context: Context, id: String): Map<String, Any>? {
        val info = installedInfo(context, id, 0) ?: return null
        return mapOf("versionName" to (info.versionName ?: ""), "versionCode" to code(info))
    }

    /**
     * What the APK at [path] is. "error" names why it can't be installed:
     * not an APK, unsigned, NeoSlot itself, older than the installed app, or
     * signed by someone else than the installed app.
     */
    fun apkInfo(context: Context, path: String): Map<String, Any> {
        val pm = context.packageManager
        val flags = signingFlag()
        val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageArchiveInfo(path, PackageManager.PackageInfoFlags.of(flags.toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageArchiveInfo(path, flags)
        } ?: return mapOf("error" to "invalid")
        info.applicationInfo?.let {
            it.sourceDir = path
            it.publicSourceDir = path
        }
        val result = mutableMapOf<String, Any>(
            "packageName" to info.packageName,
            "versionName" to (info.versionName ?: ""),
            "versionCode" to code(info),
        )
        val newSigners = signers(info)
        when {
            newSigners.isEmpty() -> result["error"] = "unsigned"
            info.packageName == context.packageName -> result["error"] = "self"
            else -> installedInfo(context, info.packageName, flags)?.let { old ->
                when {
                    code(info) < code(old) -> result["error"] = "older"
                    signers(old) != newSigners -> result["error"] = "signer"
                }
            }
        }
        return result
    }

    /** The ABIs this device runs, preferred first. */
    fun abis(): List<String> = Build.SUPPORTED_ABIS.toList()
}
