package com.vaultgallery.vault_gallery

import android.app.Activity
import android.content.Intent
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.KeyStore
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "vault_gallery/backup"
        private const val EXPORT_CHANNEL = "vault_gallery/export"
        private const val BIOMETRIC_CHANNEL = "vault_gallery/biometric"
        private const val BIOSEC_KEY_ALIAS = "vault_gallery_biometric_v1"
        private const val REQUEST_CREATE_BACKUP = 4201
        private const val REQUEST_OPEN_BACKUP = 4202
        private const val REQUEST_CREATE_EXPORT = 4203
    }

    private var pendingCreateResult: MethodChannel.Result? = null
    private var pendingOpenResult: MethodChannel.Result? = null
    private var pendingExportCreateResult: MethodChannel.Result? = null
    private var biometricPromptInFlight = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Block screenshots, screen recording, and the recents preview.
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickExportFile" -> {
                        if (pendingCreateResult != null || pendingOpenResult != null) {
                            result.error("BUSY", "Another picker is already open", null)
                            return@setMethodCallHandler
                        }
                        val name = call.argument<String>("suggestedName") ?: "vault-backup.vgbackup"
                        pendingCreateResult = result
                        try {
                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "application/octet-stream"
                                putExtra(Intent.EXTRA_TITLE, name)
                            }
                            startActivityForResult(intent, REQUEST_CREATE_BACKUP)
                        } catch (e: Exception) {
                            pendingCreateResult = null
                            result.error("PICK_FAILED", e.message, null)
                        }
                    }
                    "pickBackupFile" -> {
                        if (pendingCreateResult != null || pendingOpenResult != null) {
                            result.error("BUSY", "Another picker is already open", null)
                            return@setMethodCallHandler
                        }
                        pendingOpenResult = result
                        try {
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                            }
                            startActivityForResult(intent, REQUEST_OPEN_BACKUP)
                        } catch (e: Exception) {
                            pendingOpenResult = null
                            result.error("PICK_FAILED", e.message, null)
                        }
                    }
                    "exportVault" -> {
                        val sourcePath = call.argument<String>("sourcePath")
                        val destinationUri = call.argument<String>("destinationUri")
                        if (sourcePath == null || destinationUri == null) {
                            result.error("BAD_ARGS", "Missing sourcePath or destinationUri", null)
                            return@setMethodCallHandler
                        }
                        Thread {
                            try {
                                exportVaultZip(File(sourcePath), Uri.parse(destinationUri))
                                runOnUiThread { result.success(null) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("EXPORT_FAILED", e.message, null) }
                            }
                        }.start()
                    }
                    "importVault" -> {
                        val sourceUri = call.argument<String>("sourceUri")
                        val destinationPath = call.argument<String>("destinationPath")
                        if (sourceUri == null || destinationPath == null) {
                            result.error("BAD_ARGS", "Missing sourceUri or destinationPath", null)
                            return@setMethodCallHandler
                        }
                        Thread {
                            try {
                                importVaultZip(Uri.parse(sourceUri), File(destinationPath))
                                runOnUiThread { result.success(null) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("IMPORT_FAILED", e.message, null) }
                            }
                        }.start()
                    }
                    "verifyVault" -> {
                        val sourceUri = call.argument<String>("sourceUri")
                        if (sourceUri == null) {
                            result.error("BAD_ARGS", "Missing sourceUri", null)
                            return@setMethodCallHandler
                        }
                        Thread {
                            try {
                                verifyVaultZip(Uri.parse(sourceUri))
                                runOnUiThread { result.success(null) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("VERIFY_FAILED", e.message, null) }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, EXPORT_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickExportFile" -> {
                        if (pendingExportCreateResult != null) {
                            result.error("BUSY", "Another picker is already open", null)
                            return@setMethodCallHandler
                        }
                        val name = call.argument<String>("suggestedName") ?: "export"
                        val mime = call.argument<String>("mimeType") ?: "application/octet-stream"
                        pendingExportCreateResult = result
                        try {
                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = mime
                                putExtra(Intent.EXTRA_TITLE, name)
                            }
                            startActivityForResult(intent, REQUEST_CREATE_EXPORT)
                        } catch (e: Exception) {
                            pendingExportCreateResult = null
                            result.error("PICK_FAILED", e.message, null)
                        }
                    }
                    "copyFileToUri" -> {
                        val sourcePath = call.argument<String>("sourcePath")
                        val destinationUri = call.argument<String>("destinationUri")
                        if (sourcePath == null || destinationUri == null) {
                            result.error("BAD_ARGS", "Missing sourcePath or destinationUri", null)
                            return@setMethodCallHandler
                        }
                        Thread {
                            try {
                                copyFileToUri(File(sourcePath), Uri.parse(destinationUri))
                                runOnUiThread { result.success(null) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("EXPORT_FAILED", e.message, null) }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BIOMETRIC_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "status" -> result.success(biometricStatus())
                    "encrypt" -> {
                        val data = call.argument<ByteArray>("data")
                        if (data == null) {
                            result.error("BAD_ARGS", "Missing data", null)
                            return@setMethodCallHandler
                        }
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                            result.error("unsupported", "Biometric unlock requires Android 11+", null)
                            return@setMethodCallHandler
                        }
                        encryptBiometric(data, result)
                    }
                    "decrypt" -> {
                        val data = call.argument<ByteArray>("data")
                        if (data == null) {
                            result.error("BAD_ARGS", "Missing data", null)
                            return@setMethodCallHandler
                        }
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                            result.error("unsupported", "Biometric unlock requires Android 11+", null)
                            return@setMethodCallHandler
                        }
                        decryptBiometric(data, result)
                    }
                    "deleteKey" -> {
                        try {
                            val keyStore = loadBiometricKeyStore()
                            if (keyStore.containsAlias(BIOSEC_KEY_ALIAS)) {
                                keyStore.deleteEntry(BIOSEC_KEY_ALIAS)
                            }
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("KEY_DELETE_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun biometricStatus(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return "unsupported"
        return try {
            val manager = getSystemService(BiometricManager::class.java)
            when (manager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)) {
                BiometricManager.BIOMETRIC_SUCCESS -> "available"
                BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> "none_enrolled"
                BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE -> "no_hardware"
                BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE -> "unavailable"
                else -> "unavailable"
            }
        } catch (e: Exception) {
            "unavailable"
        }
    }

    private fun loadBiometricKeyStore(): KeyStore {
        return KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    }

    private fun getOrCreateBiometricKey(keyStore: KeyStore): SecretKey {
        if (!keyStore.containsAlias(BIOSEC_KEY_ALIAS)) {
            val generator = KeyGenerator.getInstance(
                KeyProperties.KEY_ALGORITHM_AES,
                "AndroidKeyStore"
            )
            val builder = KeyGenParameterSpec.Builder(
                BIOSEC_KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setUserAuthenticationRequired(true)
                .setInvalidatedByBiometricEnrollment(true)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                builder.setUserAuthenticationParameters(
                    0,
                    KeyProperties.AUTH_BIOMETRIC_STRONG
                )
            }
            generator.init(builder.build())
            generator.generateKey()
        }
        return keyStore.getKey(BIOSEC_KEY_ALIAS, null) as SecretKey
    }

    private fun encryptBiometric(data: ByteArray, result: MethodChannel.Result) {
        if (biometricPromptInFlight) {
            result.error("busy", "A biometric prompt is already open", null)
            return
        }
        try {
            val keyStore = loadBiometricKeyStore()
            var key = getOrCreateBiometricKey(keyStore)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            try {
                cipher.init(Cipher.ENCRYPT_MODE, key)
            } catch (e: KeyPermanentlyInvalidatedException) {
                keyStore.deleteEntry(BIOSEC_KEY_ALIAS)
                key = getOrCreateBiometricKey(keyStore)
                cipher.init(Cipher.ENCRYPT_MODE, key)
            }
            val iv = cipher.iv.copyOf()
            showBiometricPrompt(
                cipher = cipher,
                title = "Enable biometric unlock",
                result = result
            ) { authedCipher ->
                val cipherText = authedCipher.doFinal(data)
                val combined = ByteArray(iv.size + cipherText.size)
                System.arraycopy(iv, 0, combined, 0, iv.size)
                System.arraycopy(cipherText, 0, combined, iv.size, cipherText.size)
                combined
            }
        } catch (e: Exception) {
            result.error("failed", e.message, null)
        }
    }

    private fun decryptBiometric(data: ByteArray, result: MethodChannel.Result) {
        if (biometricPromptInFlight) {
            result.error("busy", "A biometric prompt is already open", null)
            return
        }
        if (data.size <= 12) {
            result.error("invalid", "Invalid biometric payload", null)
            return
        }
        try {
            val keyStore = loadBiometricKeyStore()
            if (!keyStore.containsAlias(BIOSEC_KEY_ALIAS)) {
                result.error("no_key", "No biometric key enrolled", null)
                return
            }
            val key = keyStore.getKey(BIOSEC_KEY_ALIAS, null) as? SecretKey
            if (key == null) {
                result.error("no_key", "No biometric key enrolled", null)
                return
            }
            val iv = data.copyOfRange(0, 12)
            val cipherText = data.copyOfRange(12, data.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            try {
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            } catch (e: KeyPermanentlyInvalidatedException) {
                try {
                    keyStore.deleteEntry(BIOSEC_KEY_ALIAS)
                } catch (_: Exception) {
                }
                result.error("invalidated", "Biometric key was invalidated", null)
                return
            }
            showBiometricPrompt(
                cipher = cipher,
                title = "Unlock Vault Gallery",
                result = result
            ) { authedCipher ->
                authedCipher.doFinal(cipherText)
            }
        } catch (e: Exception) {
            result.error("failed", e.message, null)
        }
    }

    private fun showBiometricPrompt(
        cipher: Cipher,
        title: String,
        result: MethodChannel.Result,
        onAuthenticated: (Cipher) -> ByteArray
    ) {
        if (biometricPromptInFlight) {
            result.error("busy", "A biometric prompt is already open", null)
            return
        }
        biometricPromptInFlight = true
        try {
            val executor = mainExecutor
            val prompt = BiometricPrompt.Builder(this)
                .setTitle(title)
                .setSubtitle("Vault Gallery")
                .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                .setNegativeButton("Cancel", executor) { _, _ ->
                    if (biometricPromptInFlight) {
                        biometricPromptInFlight = false
                        result.error("cancelled", "Biometric prompt cancelled", null)
                    }
                }
                .build()
            prompt.authenticate(
                BiometricPrompt.CryptoObject(cipher),
                CancellationSignal(),
                executor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(
                        authResult: BiometricPrompt.AuthenticationResult
                    ) {
                        if (!biometricPromptInFlight) return
                        biometricPromptInFlight = false
                        try {
                            val authedCipher = authResult.cryptoObject?.cipher ?: cipher
                            result.success(onAuthenticated(authedCipher))
                        } catch (e: Exception) {
                            result.error("failed", e.message, null)
                        }
                    }

                    override fun onAuthenticationError(
                        errorCode: Int,
                        errString: CharSequence
                    ) {
                        if (!biometricPromptInFlight) return
                        biometricPromptInFlight = false
                        val code = when (errorCode) {
                            BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
                            BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED -> "cancelled"
                            BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS -> "none_enrolled"
                            BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT -> "no_hardware"
                            BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE -> "unavailable"
                            BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
                            BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT -> "lockout"
                            else -> "error"
                        }
                        result.error(code, errString.toString(), errorCode)
                    }
                }
            )
        } catch (e: Exception) {
            biometricPromptInFlight = false
            result.error("unavailable", e.message, null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQUEST_CREATE_BACKUP -> {
                val result = pendingCreateResult
                pendingCreateResult = null
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                result?.success(uri?.toString())
            }
            REQUEST_OPEN_BACKUP -> {
                val result = pendingOpenResult
                pendingOpenResult = null
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                result?.success(uri?.toString())
            }
            REQUEST_CREATE_EXPORT -> {
                val result = pendingExportCreateResult
                pendingExportCreateResult = null
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                result?.success(uri?.toString())
            }
        }
    }

    private fun copyFileToUri(source: File, destinationUri: Uri) {
        if (!source.isFile) throw IllegalStateException("Missing export source")
        val out = contentResolver.openOutputStream(destinationUri, "w")
            ?: throw IllegalStateException("Could not open export destination")
        out.use { output ->
            FileInputStream(source).use { input ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    output.write(buffer, 0, read)
                }
                output.flush()
            }
        }
    }

    private fun exportVaultZip(sourceDir: File, destinationUri: Uri) {
        val source = sourceDir.canonicalFile
        val out = contentResolver.openOutputStream(destinationUri, "w")
            ?: throw IllegalStateException("Could not open backup destination")
        out.use { raw ->
            ZipOutputStream(raw).use { zip ->
                zip.setLevel(1)
                addFileToZip(zip, File(source, "header.bin"), "header.bin")
                addFileToZip(zip, File(source, "vault.db"), "vault.db")
                addDirToZip(zip, File(source, "blobs"), "blobs")
                addDirToZip(zip, File(source, "thumbs"), "thumbs")
            }
        }
    }

    private fun addDirToZip(zip: ZipOutputStream, dir: File, prefix: String) {
        if (!dir.isDirectory) return
        val files = dir.listFiles() ?: return
        for (file in files) {
            if (!file.isFile) continue
            val name = file.name
            if (name.endsWith(".part") || name.endsWith(".tmp")) continue
            addFileToZip(zip, file, "$prefix/$name")
        }
    }

    private fun addFileToZip(zip: ZipOutputStream, file: File, entryName: String) {
        if (!file.isFile) throw IllegalStateException("Missing vault file: $entryName")
        zip.putNextEntry(ZipEntry(entryName))
        FileInputStream(file).use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                zip.write(buffer, 0, read)
            }
        }
        zip.closeEntry()
    }

    private fun importVaultZip(sourceUri: Uri, destinationDir: File) {
        val destRoot = destinationDir.canonicalFile
        if (!destRoot.isDirectory && !destRoot.mkdirs()) {
            throw IllegalStateException("Could not create vault folder")
        }
        val input = contentResolver.openInputStream(sourceUri)
            ?: throw IllegalStateException("Could not open backup file")
        input.use { raw ->
            ZipInputStream(raw).use { zip ->
                val buffer = ByteArray(64 * 1024)
                var entries = 0
                while (true) {
                    val entry = zip.nextEntry ?: break
                    entries++
                    if (entries > 250000) throw IllegalStateException("Backup has too many entries")
                    if (entry.isDirectory) {
                        zip.closeEntry()
                        continue
                    }
                    val name = entry.name
                    if (!isAllowedBackupEntry(name)) {
                        zip.closeEntry()
                        continue
                    }
                    val destFile = File(destRoot, name)
                    // Defend against zip-slip even after name validation.
                    if (!destFile.canonicalPath.startsWith(destRoot.path + File.separator)) {
                        zip.closeEntry()
                        continue
                    }
                    destFile.parentFile?.mkdirs()
                    FileOutputStream(destFile).use { out ->
                        while (true) {
                            val read = zip.read(buffer)
                            if (read <= 0) break
                            out.write(buffer, 0, read)
                        }
                    }
                    zip.closeEntry()
                }
            }
        }
        if (!File(destRoot, "header.bin").isFile || !File(destRoot, "vault.db").isFile) {
            throw IllegalStateException("Backup is missing header.bin or vault.db")
        }
    }

    /// Re-opens an exported backup archive and reads every entry to the end so
    /// ZipInputStream validates CRCs; also checks the header magic/size and
    /// that header.bin + vault.db exist.
    private fun verifyVaultZip(sourceUri: Uri) {
        val input = contentResolver.openInputStream(sourceUri)
            ?: throw IllegalStateException("Could not re-open backup file")
        var sawHeader = false
        var sawDb = false
        var dbSize = 0L
        input.use { raw ->
            ZipInputStream(raw).use { zip ->
                val buffer = ByteArray(64 * 1024)
                var entries = 0
                while (true) {
                    val entry = zip.nextEntry ?: break
                    entries++
                    if (entries > 250000) throw IllegalStateException("Backup has too many entries")
                    if (entry.isDirectory) {
                        zip.closeEntry()
                        continue
                    }
                    val name = entry.name
                    if (!isAllowedBackupEntry(name)) {
                        throw IllegalStateException("Unexpected backup entry: $name")
                    }
                    val headerOut = if (name == "header.bin") java.io.ByteArrayOutputStream() else null
                    while (true) {
                        val read = zip.read(buffer)
                        if (read <= 0) break
                        if (name == "vault.db") dbSize += read
                        headerOut?.write(buffer, 0, read)
                    }
                    if (name == "header.bin") {
                        val bytes = headerOut!!.toByteArray()
                        if (bytes.size != 256 ||
                            bytes[0] != 'V'.code.toByte() ||
                            bytes[1] != 'G'.code.toByte() ||
                            bytes[2] != 'H'.code.toByte() ||
                            bytes[3] != '1'.code.toByte()
                        ) {
                            throw IllegalStateException("Backup header is invalid")
                        }
                        sawHeader = true
                    } else if (name == "vault.db") {
                        sawDb = true
                    }
                    zip.closeEntry()
                }
            }
        }
        if (!sawHeader || !sawDb || dbSize <= 0L) {
            throw IllegalStateException("Backup is missing header.bin or vault.db")
        }
    }

    private fun isAllowedBackupEntry(name: String): Boolean {
        if (name.contains('\\') || name.startsWith("/")) return false
        val parts = name.split("/")
        if (parts.any { it.isEmpty() || it == "." || it == ".." }) return false
        if (parts.size == 1) {
            return parts[0] == "header.bin" || parts[0] == "vault.db"
        }
        if (parts.size == 2) {
            return (parts[0] == "blobs" || parts[0] == "thumbs") &&
                !parts[1].endsWith(".part") && !parts[1].endsWith(".tmp")
        }
        return false
    }
}
