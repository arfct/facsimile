package com.artifact.facsimile

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Files in the app's own storage:
 *
 *     faxes/<id>.png         a rendered fax, 1-bit, `width` pixels wide
 *     faxes/<id>.json        its SavedFax record
 *     recents.json           the last recipients faxed, newest first
 *     people.json            people saved from links: handle and name
 *
 * The machine itself (with its token, encrypted) is in [MachinePrefs].
 * The app, the widget and the share target are one process, so one folder.
 */
class FaxStore(val root: File) {
    val faxesDirectory: File get() = File(root, "faxes")
    val recentsFile: File get() = File(root, "recents.json")

    fun imageFile(fax: SavedFax): File = File(faxesDirectory, fax.file)

    @Synchronized
    fun saveFax(
        id: String,
        png: ByteArray,
        width: Int,
        height: Int,
        ref: String?,
        from: Party?,
        date: String?,
        receivedAt: Long = System.currentTimeMillis(),
    ): SavedFax {
        faxesDirectory.mkdirs()
        val safe = fileSafe(id)
        val record = SavedFax(id, ref, from, date, width, height, receivedAt, "$safe.png")
        writeAtomic(File(faxesDirectory, record.file), png)
        writeAtomic(File(faxesDirectory, "$safe.json"), record.toJson().toString(2).toByteArray())
        return record
    }

    /** Marks a saved fax printed or not on the receipt printer. Returns the new record. */
    @Synchronized
    fun setUnprinted(id: String, unprinted: Boolean): SavedFax? {
        val file = File(faxesDirectory, "${fileSafe(id)}.json")
        val record = runCatching { SavedFax.fromJson(JSONObject(file.readText())) }.getOrNull() ?: return null
        if (record.unprinted == unprinted) return record
        val next = record.copy(unprinted = unprinted)
        writeAtomic(file, next.toJson().toString(2).toByteArray())
        return next
    }

    /** Every saved fax, oldest first. */
    fun listFaxes(): List<SavedFax> {
        val files = faxesDirectory.listFiles { f -> f.name.endsWith(".json") } ?: return emptyList()
        return files.mapNotNull { f -> runCatching { SavedFax.fromJson(JSONObject(f.readText())) }.getOrNull() }
            .sortedWith(compareBy<SavedFax> { it.receivedAt }.thenBy { it.id })
    }

    fun latest(): SavedFax? = listFaxes().lastOrNull()

    fun contains(id: String): Boolean = File(faxesDirectory, "${fileSafe(id)}.json").exists()

    fun remove(id: String) {
        File(faxesDirectory, "${fileSafe(id)}.json").delete()
        File(faxesDirectory, "${fileSafe(id)}.png").delete()
    }

    fun removeAllFaxes() {
        faxesDirectory.deleteRecursively()
    }

    // Recents

    fun recentRecipients(): List<Recipient> {
        if (!recentsFile.exists()) return emptyList()
        return runCatching {
            val array = JSONArray(recentsFile.readText())
            (0 until array.length()).mapNotNull { Recipient.fromJson(array.getJSONObject(it)) }
        }.getOrDefault(emptyList())
    }

    @Synchronized
    fun rememberRecipient(recipient: Recipient): List<Recipient> {
        val list = recentRecipients().filter { it.number != recipient.number }.toMutableList()
        list.add(0, Recipient(recipient.name, recipient.number, null))
        val kept = list.take(RECENT_LIMIT)
        root.mkdirs()
        val array = JSONArray()
        kept.forEach { array.put(it.toJson()) }
        writeAtomic(recentsFile, array.toString().toByteArray())
        return kept
    }

    fun forgetRecents() {
        recentsFile.delete()
    }

    // People

    val peopleFile: File get() = File(root, "people.json")

    fun people(): List<Person> {
        if (!peopleFile.exists()) return emptyList()
        return runCatching {
            val array = JSONArray(peopleFile.readText())
            (0 until array.length()).mapNotNull { Person.fromJson(array.getJSONObject(it)) }
        }.getOrDefault(emptyList())
    }

    /** Saves [person] (replacing one with the same handle), sorted by name. Returns the list. */
    @Synchronized
    fun savePerson(person: Person): List<Person> {
        val list = (people().filter { it.handle != person.handle } + person)
            .sortedWith(compareBy<Person> { (it.name ?: it.handle).uppercase() }.thenBy { it.handle })
        root.mkdirs()
        val array = JSONArray()
        list.forEach { array.put(it.toJson()) }
        writeAtomic(peopleFile, array.toString().toByteArray())
        return list
    }

    fun forgetPeople() {
        peopleFile.delete()
    }

    private fun writeAtomic(file: File, bytes: ByteArray) {
        val tmp = File(file.parentFile, ".${file.name}.tmp")
        tmp.writeBytes(bytes)
        if (!tmp.renameTo(file)) {
            file.delete()
            tmp.renameTo(file)
        }
    }

    companion object {
        const val RECENT_LIMIT = 8

        /** IDs come from the server; keep them to characters safe in a file name. */
        fun fileSafe(id: String): String {
            val mapped = id.map { if (it.isLetterOrDigit() && it.code < 128 || it == '-' || it == '_') it else '_' }
                .joinToString("")
            return mapped.ifEmpty { "fax" }
        }
    }
}
