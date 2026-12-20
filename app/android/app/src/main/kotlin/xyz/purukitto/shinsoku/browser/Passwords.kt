package xyz.purukitto.shinsoku.browser

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Sign-ins saved from the browser, kept in one file encrypted with a key in
 * Android's keystore, which never leaves it. Pages never read them: the
 * browser fills a form only when asked to, and only on the site it was saved
 * for. Dart sees sites and user names, and a password only after the screen
 * lock has been confirmed.
 */
object Passwords {
    class Login(val origin: String, val user: String, val password: String, val updated: Long)

    private const val KEY = "shinsoku_passwords"
    private lateinit var file: File
    private var logins = mutableListOf<Login>()

    /** Sites the user said never to offer saving for. */
    private var never = mutableSetOf<String>()
    private var loaded = false

    fun init(context: Context) {
        file = File(context.filesDir, "passwords.bin")
    }

    @Synchronized
    private fun load() {
        if (loaded) return
        loaded = true
        if (!file.exists()) return
        try {
            val raw = file.readBytes()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, raw, 0, 12))
            val json = JSONObject(String(cipher.doFinal(raw, 12, raw.size - 12)))
            val list = json.optJSONArray("logins") ?: JSONArray()
            logins = (0 until list.length()).map {
                val o = list.getJSONObject(it)
                Login(o.getString("origin"), o.getString("user"), o.getString("password"), o.optLong("updated"))
            }.toMutableList()
            val n = json.optJSONArray("never") ?: JSONArray()
            never = (0 until n.length()).map { n.getString(it) }.toMutableSet()
        } catch (e: Exception) {
            // the key went with a reinstall or a reset: start again
            logins = mutableListOf()
        }
    }

    @Synchronized
    private fun save() {
        val json = JSONObject()
        json.put(
            "logins",
            JSONArray(
                logins.map {
                    JSONObject().put("origin", it.origin).put("user", it.user)
                        .put("password", it.password).put("updated", it.updated)
                },
            ),
        )
        json.put("never", JSONArray(never.toList()))
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val sealed = cipher.doFinal(json.toString().toByteArray())
        val tmp = File(file.path + ".tmp")
        tmp.writeBytes(cipher.iv + sealed)
        tmp.renameTo(file)
    }

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getEntry(KEY, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(KEY, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    @Synchronized
    fun forSite(origin: String): List<Login> {
        load()
        return logins.filter { it.origin == origin }
    }

    @Synchronized
    fun all(): List<Map<String, Any>> {
        load()
        return logins.sortedBy { it.origin }.map {
            mapOf("origin" to it.origin, "user" to it.user, "updated" to it.updated)
        }
    }

    @Synchronized
    fun password(origin: String, user: String): String? {
        load()
        return logins.firstOrNull { it.origin == origin && it.user == user }?.password
    }

    /** Whether saving [user]'s [password] for [origin] is worth asking: "new" or "update", else null. */
    @Synchronized
    fun offerKind(origin: String, user: String, password: String): String? {
        load()
        if (origin in never) return null
        val have = logins.firstOrNull { it.origin == origin && it.user == user } ?: return "new"
        return if (have.password == password) null else "update"
    }

    @Synchronized
    fun put(origin: String, user: String, password: String) {
        load()
        logins.removeAll { it.origin == origin && it.user == user }
        logins.add(Login(origin, user, password, System.currentTimeMillis()))
        save()
    }

    @Synchronized
    fun remove(origin: String, user: String) {
        load()
        logins.removeAll { it.origin == origin && it.user == user }
        save()
    }

    @Synchronized
    fun neverFor(origin: String) {
        load()
        never.add(origin)
        save()
    }

    @Synchronized
    fun neverSites(): List<String> {
        load()
        return never.sorted()
    }

    @Synchronized
    fun allowAgain(origin: String) {
        load()
        never.remove(origin)
        save()
    }
}
