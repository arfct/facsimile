package com.artifact.facsimile

import com.sun.net.httpserver.HttpServer
import org.json.JSONObject
import java.net.InetSocketAddress

/** A server on 127.0.0.1 that takes photos and faxes as the real one does, and keeps what it was sent. */
class FakeFaxServer {
    var status = 201
    val photos = LinkedHashMap<String, ByteArray>()
    /** Each photo's content type, by its ID. */
    val types = HashMap<String, String?>()
    val faxes = mutableListOf<JSONObject>()
    val server: HttpServer = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        createContext("/") { x ->
            val body = x.requestBody.readBytes()
            val path = x.requestURI.path
            var code = 204
            var answer = ""
            if (x.requestMethod == "PUT" && path.startsWith("/api/v1/photos/")) {
                photos[path.substringAfterLast('/')] = body
                types[path.substringAfterLast('/')] = x.requestHeaders.getFirst("Content-Type")
            } else if (x.requestMethod == "POST" && path == "/api/v1/faxes") {
                faxes.add(JSONObject(body.toString(Charsets.UTF_8)))
                code = status
                answer = if (status == 201) """{"ref":"FX-000900","transmissions":[{}],"recipients":[]}""" else """{"error":"no-machine"}"""
            } else {
                code = 500
            }
            val bytes = answer.toByteArray()
            x.sendResponseHeaders(code, if (bytes.isEmpty()) -1 else bytes.size.toLong())
            if (bytes.isNotEmpty()) x.responseBody.write(bytes)
            x.close()
        }
        start()
    }
    val url get() = "http://127.0.0.1:${server.address.port}"
}
