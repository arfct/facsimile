package com.artifact.facsimile

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/** An HTTP error from the server, with the body's text when it has one. */
class ApiError(val status: Int, val body: String) : IOException("$status $body") {
    /** The server does not know the machine's token. Its own words, so another 401 on the way does not count. */
    val isSignedOut: Boolean get() = status == 401 && body == "unauthorized"
}

/**
 * The wire in docs/plans/2026-12-12-first-build.md, "The wire".
 * `/api/v1` is for sending, `/v1` for receiving; in `wrangler dev` both are on one origin.
 */
class ApiClient(server: String, private val token: String? = null) {
    private val base = server.trimEnd('/')

    /** A claim's answer; [account] is the account's addresses (a server from before linked numbers sends none). */
    data class Registration(val id: String, val token: String, val handle: String? = null, val account: Account? = null)

    /** One recipient's outcome in the send response. */
    data class RecipientResult(val to: String, val status: String, val error: String?)

    data class Sent(val ref: String, val transmissions: Int, val recipients: List<RecipientResult>, /** The fax ID the phone made. */ val id: String = "")

    // Accounts

    /**
     * Asks the server to text a six-digit code to [number] (or mail it to an address). `202`, no body.
     * Returns false when the server answers `200 { "codeRequired": false }` (the review account): then claim with no code.
     */
    suspend fun requestCode(number: String): Boolean {
        val body = JSONObject().put("number", number).put("session", codeSession)
        val text = request("POST", "/api/v1/verifications", body.toString().toByteArray(), JSON, auth = false, expect = setOf(200, 202, 204)).text
        return runCatching { JSONObject(text).optBoolean("codeRequired", true) }.getOrDefault(true)
    }

    /** Claims [number] with the [code] texted to it, or with none when the server needs none. */
    suspend fun register(name: String, number: String, code: String?, kind: String = "phone", width: Int = 384): Registration {
        val body = JSONObject().put("name", name).put("number", number).put("kind", kind).put("width", width)
        if (code != null) body.put("code", code)
        val text = request("POST", "/api/v1/machines", body.toString().toByteArray(), JSON, auth = false, expect = setOf(200, 201)).text
        val o = JSONObject(text)
        return Registration(o.getString("id"), o.getString("token"), DeepLink.handle(o.optStringOrNull("handle")), Account.fromJson(o))
    }

    /**
     * ADD BY SERVER: claims an Epson printer by Server Direct Print on [number], this machine's
     * address, with this machine's token and no code. The answer's text, with `epson_id`
     * ([ServerPrinterSetup.parse]). `400 bad-transport` from a server without it.
     */
    suspend fun claimServerPrinter(number: String): String =
        request("POST", ServerPrinterSetup.PATH, ServerPrinterSetup.body(number).toString().toByteArray(), JSON, auth = true, expect = setOf(200, 201)).text

    // Linked numbers (docs/plans/2026-12-14-linked-numbers.md, "API"). Each answers the account.

    /** `GET /api/v1/account`. */
    suspend fun account(): Account = parseAccount(request("GET", ACCOUNT_PATH, null, null, auth = true, expect = setOf(200)).text)

    /** `POST /api/v1/account/numbers {number, code}`: links [number] with the [code] sent to it. */
    suspend fun linkNumber(number: String, code: String): Account {
        val body = JSONObject().put("number", number).put("code", code)
        return parseAccount(request("POST", "$ACCOUNT_PATH/numbers", body.toString().toByteArray(), JSON, auth = true, expect = setOf(200, 201)).text)
    }

    /** `DELETE /api/v1/account/numbers/{number}`. */
    suspend fun unlinkNumber(number: String): Account =
        parseAccount(request("DELETE", numberPath(number), null, null, auth = true, expect = setOf(200)).text)

    /** `PUT /api/v1/account/default {number}`. */
    suspend fun setDefaultNumber(number: String): Account {
        val body = JSONObject().put("number", number)
        return parseAccount(request("PUT", "$ACCOUNT_PATH/default", body.toString().toByteArray(), JSON, auth = true, expect = setOf(200)).text)
    }

    /** Renames this machine: the name faxes it sends from now on are headed with. Returns the name as stored. 400 `bad-name`. */
    suspend fun rename(name: String): String {
        val text = request(RENAME_METHOD, RENAME_PATH, renameBody(name), JSON, auth = true, expect = setOf(200)).text
        return runCatching { JSONObject(text).optStringOrNull("name") }.getOrNull() ?: name
    }

    // Sending

    suspend fun uploadPhoto(id: String, photo: ByteArray, type: String = "image/jpeg") {
        request("PUT", "/api/v1/photos/$id", photo, type, auth = true, expect = setOf(200, 201, 204))
    }

    /** [machines], when given, are the only machines that receive it: the account's own, for a self send to one machine. */
    suspend fun sendFax(id: String, to: List<String>, html: String, photos: List<String>, machines: List<String>? = null): Sent {
        val body = JSONObject()
            .put("id", id)
            .put("to", JSONArray(to))
            .put("html", html)
            .put("photos", JSONArray(photos))
        if (!machines.isNullOrEmpty()) body.put("machines", JSONArray(machines))
        val text = request("POST", "/api/v1/faxes", body.toString().toByteArray(), JSON, auth = true, expect = setOf(200, 201, 202)).text
        return parseSent(text)
    }

    /** `GET /api/v1/account/machines`: the account's other machines, most recently seen first. */
    suspend fun accountMachines(): List<AccountMachine> =
        AccountMachine.parseList(request("GET", "$ACCOUNT_PATH/machines", null, null, auth = true, expect = setOf(200)).text)

    /** `GET /api/v1/faxes/{id}/report`: the body, or null for `404` (the fax's records are deleted). */
    suspend fun report(faxId: String): String? {
        val r = request("GET", "/api/v1/faxes/$faxId/report", null, null, auth = true, expect = setOf(200, 404), readTimeoutMs = 15_000)
        return if (r.status == 404) null else r.text
    }

    /** `GET /api/v1/faxes/{id}/receipts`: the body, or null for `404`. docs/plans/2026-12-20-viewed-printed.md. */
    suspend fun receipts(faxId: String): String? {
        val r = request("GET", "/api/v1/faxes/$faxId/receipts", null, null, auth = true, expect = setOf(200, 404), readTimeoutMs = 15_000)
        return if (r.status == 404) null else r.text
    }

    /**
     * `DELETE /api/v1/faxes/{id}`: cancels what the server still holds of a sent fax and deletes
     * its receipts. True for `200`, false for `404` (not this account's, or gone); both are done.
     * docs/plans/2026-12-21-print-and-delete.md.
     */
    suspend fun deleteFax(faxId: String): Boolean =
        request("DELETE", "/api/v1/faxes/$faxId", null, null, auth = true, expect = setOf(200, 404), readTimeoutMs = 15_000).status == 200

    // Receiving

    /** A poll's transmission JSON (null for `204`) and this machine's handle from the `Facsimile-Handle` header. */
    data class Poll(val text: String?, val handle: String?)

    suspend fun poll(machineId: String, wait: Int = 25): Poll {
        val r = request("GET", "/v1/machines/$machineId/poll?wait=$wait", null, null, auth = true, expect = setOf(200, 204), readTimeoutMs = (wait + 20) * 1000)
        return Poll(if (r.status == 204 || r.text.isBlank()) null else r.text, DeepLink.handle(r.handle))
    }

    suspend fun photo(transmission: String, index: Int): Pair<ByteArray, String?> {
        val r = request("GET", "/v1/transmissions/$transmission/photos/$index", null, null, auth = true, expect = setOf(200))
        return r.bytes to r.contentType
    }

    suspend fun confirmPrinted(transmission: String): Int =
        request("POST", "/v1/transmissions/$transmission/printed", null, null, auth = true, expect = setOf(200, 204)).status

    /** Tells the sender the fax was `viewed` or `printed`. False for `404`: no receipt for it here, ever. */
    suspend fun postReceipt(transmission: String, event: String): Boolean {
        val body = JSONObject().put("event", event)
        return request("POST", "/v1/transmissions/$transmission/receipt", body.toString().toByteArray(), JSON, auth = true, expect = setOf(204, 404)).status == 204
    }

    suspend fun reportFailed(transmission: String, reason: String): Int {
        val body = JSONObject().put("reason", reason.take(500))
        return request("POST", "/v1/transmissions/$transmission/failed", body.toString().toByteArray(), JSON, auth = true, expect = setOf(200, 204)).status
    }

    // E-readers (docs/plans/2026-12-13-crosspoint.md, "API"; docs/plans/2026-12-13-reader-pairing.md, "Server API")

    /**
     * Approves the reader showing [code] (`XXXX-XXXX`) for this machine, which
     * replaces any earlier reader. `204`; an [ApiError] `404 unknown-code` or
     * `410 expired-code`.
     */
    suspend fun pairReader(machineId: String, code: String) {
        val body = JSONObject().put("code", code)
        request("POST", "/v1/machines/$machineId/reader/pair", body.toString().toByteArray(), JSON, auth = true, expect = setOf(200, 204))
    }

    /** Forgets the reader and its page. */
    suspend fun removeReader(machineId: String) {
        request("DELETE", "/v1/machines/$machineId/reader", null, null, auth = true, expect = setOf(200, 204, 404))
    }

    /** The page the reader shows next, a BMP. `404 no-reader` (an [ApiError]) when no reader is set up. */
    suspend fun putReaderScreen(machineId: String, bmp: ByteArray) {
        request("PUT", "/v1/machines/$machineId/reader/screen", bmp, "image/bmp", auth = true, expect = setOf(200, 204))
    }

    // Push (docs/plans/2026-12-14-push.md, decision 2)

    /** Registers this install's FCM [pushToken] for the machine, replacing any it had. `204`. */
    suspend fun putPushToken(machineId: String, pushToken: String) {
        val body = JSONObject().put("platform", "android").put("token", pushToken)
        request("PUT", "/v1/machines/$machineId/push", body.toString().toByteArray(), JSON, auth = true, expect = setOf(200, 204))
    }

    /** Removes the machine's push token: no more pushes to this install. `204`. */
    suspend fun deletePushToken(machineId: String) {
        request("DELETE", "/v1/machines/$machineId/push", null, null, auth = true, expect = setOf(200, 204, 404))
    }

    // Plumbing

    private class Response(val status: Int, val bytes: ByteArray, val contentType: String?, val handle: String? = null) {
        val text: String get() = bytes.toString(Charsets.UTF_8)
    }

    private suspend fun request(
        method: String,
        path: String,
        body: ByteArray?,
        contentType: String?,
        auth: Boolean,
        expect: Set<Int>,
        readTimeoutMs: Int = 30_000,
    ): Response = withContext(Dispatchers.IO) {
        val connection = URL(base + path).openConnection() as HttpURLConnection
        try {
            connection.requestMethod = method
            connection.connectTimeout = 10_000
            connection.readTimeout = readTimeoutMs
            connection.useCaches = false
            if (auth && token != null) connection.setRequestProperty("Authorization", "Bearer $token")
            if (body != null) {
                connection.doOutput = true
                contentType?.let { connection.setRequestProperty("Content-Type", it) }
                connection.setFixedLengthStreamingMode(body.size)
                connection.outputStream.use { it.write(body) }
            }
            val status = connection.responseCode
            val stream = if (status >= 400) connection.errorStream else connection.inputStream
            val bytes = stream?.use { it.readBytes() } ?: ByteArray(0)
            if (status !in expect) {
                logError(Tag.API, "$method ${path.substringBefore('?')} -> $status")
                throw ApiError(status, message(bytes))
            }
            Response(status, bytes, connection.contentType, connection.getHeaderField(HANDLE_HEADER))
        } finally {
            connection.disconnect()
        }
    }

    companion object {
        private const val JSON = "application/json"
        /**
         * Lets the server limit the codes one run of the app asks for. Made anew at each launch and never stored,
         * so it does not identify the phone.
         */
        private val codeSession = java.util.UUID.randomUUID().toString()
        /** Every poll response, 200 or 204, names the machine's own handle here. */
        const val HANDLE_HEADER = "Facsimile-Handle"

        /** Renaming: `PATCH /api/v1/machines/me` with `{ name }` and the token (Android's HttpURLConnection takes PATCH). */
        const val RENAME_METHOD = "PATCH"
        const val RENAME_PATH = "/api/v1/machines/me"

        const val ACCOUNT_PATH = "/api/v1/account"

        /** An address's path for DELETE, URL-encoded: `+` as `%2B`, `@` as `%40`. */
        fun numberPath(number: String): String =
            "$ACCOUNT_PATH/numbers/" + java.net.URLEncoder.encode(number, "UTF-8").replace("+", "%20")

        /** An account answer; an answer without one is an [ApiError] as a bad body would be. */
        fun parseAccount(text: String): Account =
            Account.parse(text) ?: throw ApiError(200, "no-account")

        fun renameBody(name: String): ByteArray = JSONObject().put("name", name).toString().toByteArray()

        /** The error text from a JSON body `{ "error": … }` or the raw body. */
        fun message(bytes: ByteArray): String {
            val text = bytes.toString(Charsets.UTF_8)
            runCatching {
                val o = JSONObject(text)
                o.optStringOrNull("error")?.let { return it }
                o.optStringOrNull("message")?.let { return it }
            }
            val trimmed = text.take(300).trim()
            return trimmed.ifEmpty { "NO RESPONSE BODY" }
        }

        fun parseSent(text: String): Sent {
            val o = runCatching { JSONObject(text) }.getOrDefault(JSONObject())
            val recipients = o.optJSONArray("recipients")?.let { a ->
                (0 until a.length()).mapNotNull { i ->
                    a.optJSONObject(i)?.let {
                        RecipientResult(it.optString("to"), it.optString("status"), it.optStringOrNull("error"))
                    }
                }
            }.orEmpty()
            return Sent(o.optString("ref"), o.optJSONArray("transmissions")?.length() ?: 0, recipients)
        }
    }
}
