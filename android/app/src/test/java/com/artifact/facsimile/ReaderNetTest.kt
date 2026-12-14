package com.artifact.facsimile

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread

class ReaderNetTest {
    @Test
    fun parsesNamesAddressesAndPorts() {
        assertEquals(ReaderNet.Endpoint("crosspoint.local"), ReaderNet.parse(" http://CrossPoint.local/ "))
        assertEquals(ReaderNet.Endpoint("10.0.5.219"), ReaderNet.parse("10.0.5.219"))
        assertEquals(ReaderNet.Endpoint("10.0.5.219"), ReaderNet.parse("http://10.0.5.219/api/status?x=1"))
        assertEquals(ReaderNet.Endpoint("192.168.1.9", 8080), ReaderNet.parse("192.168.1.9:8080"))
        assertEquals(ReaderNet.Endpoint("fe80::1%wlan0", 80), ReaderNet.parse("[fe80::1%wlan0]"))
        assertEquals(ReaderNet.Endpoint("fd00::5", 81), ReaderNet.parse("[fd00::5]:81"))
        assertEquals(ReaderNet.Endpoint("fe80::1"), ReaderNet.parse("fe80::1"))
        assertNull(ReaderNet.parse(""))
        assertNull(ReaderNet.parse("   "))
        assertNull(ReaderNet.parse("10.0.5.219:0"))
        assertNull(ReaderNet.parse("10.0.5.219:70000"))
        assertNull(ReaderNet.parse("10.0.5.219:http"))
        assertNull(ReaderNet.parse("user@10.0.5.219"))
        assertNull(ReaderNet.parse("cross point.local"))
        assertNull(ReaderNet.parse("a..local"))
        assertNull(ReaderNet.parse("[fe80::1]x"))
    }

    @Test
    fun endpointText() {
        assertEquals("10.0.5.219", ReaderNet.Endpoint("10.0.5.219").text)
        assertEquals("10.0.5.219:8080", ReaderNet.Endpoint("10.0.5.219", 8080).text)
        assertEquals("[fe80::1]:81", ReaderNet.Endpoint("fe80::1", 81).text)
    }

    @Test
    fun onlyLocalHosts() {
        for (h in listOf("10.0.5.219", "10.255.255.255", "172.16.0.1", "172.31.9.9", "192.168.0.10", "169.254.1.2", "crosspoint.local", "picco.local", "fe80::1", "fd12:3456::1", "fc00::1")) {
            assertTrue(h, ReaderNet.isAllowedHost(h))
        }
        for (h in listOf("8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "127.0.0.1", "0.0.0.0", "100.71.227.20", "facsimile.fyi", "local", ".local", "crosspoint.local.evil.com", "2001:db8::1", "::1", "256.1.1.1")) {
            assertFalse(h, ReaderNet.isAllowedHost(h))
        }
        assertTrue(ReaderNet.isLocal(InetAddress.getByName("10.0.5.219")))
        assertTrue(ReaderNet.isLocal(InetAddress.getByName("fe80::1")))
        assertFalse(ReaderNet.isLocal(InetAddress.getByName("127.0.0.1")))
        assertFalse(ReaderNet.isLocal(InetAddress.getByName("1.1.1.1")))
        assertFalse(ReaderNet.isLocal(InetAddress.getByName("::1")))
    }

    @Test
    fun discoveryReply() {
        assertEquals("CrossPoint-Reader-9C96D5E2082C", ReaderNet.parseReply("crosspoint (on CrossPoint-Reader-9C96D5E2082C);81"))
        assertEquals("picco", ReaderNet.parseReply("crosspoint (on picco);81\n"))
        assertNull(ReaderNet.parseReply("hello"))
        assertNull(ReaderNet.parseReply("crosspoint (on x)"))
        assertNull(ReaderNet.parseReply("printer (on x);81"))
    }

    @Test
    fun statusIsAReader() {
        assertTrue(ReaderNet.isReaderStatus("""{"firmwareFamily":"crosspoint","ip":"10.0.5.219","mode":"STA","device":"picco"}"""))
        assertTrue(ReaderNet.isReaderStatus("""{"version":"1.2","pluginApi":1}"""))
        assertFalse(ReaderNet.isReaderStatus("""{"ok":true}"""))
        assertFalse(ReaderNet.isReaderStatus("<html>router</html>"))
    }

    @Test
    fun subnet() {
        val hosts = ReaderNet.subnetHosts("10.0.5.42")
        assertEquals(253, hosts.size)
        assertEquals("10.0.5.1", hosts.first())
        assertEquals("10.0.5.254", hosts.last())
        assertFalse("10.0.5.42" in hosts)
        assertEquals("10.0.5.255", ReaderNet.broadcast("10.0.5.42", 24))
        assertEquals("10.0.7.255", ReaderNet.broadcast("10.0.5.42", 22))
        assertEquals("192.168.255.255", ReaderNet.broadcast("192.168.1.2", 16))
        assertNull(ReaderNet.broadcast("10.0.5.42", 32))
        assertNull(ReaderNet.broadcast("nope", 24))
    }

    @Test
    fun requestIsByteExact() {
        val e = ReaderNet.Endpoint("10.0.5.219")
        assertEquals(
            "GET /api/status HTTP/1.0\r\nHost: 10.0.5.219\r\nUser-Agent: Facsimile\r\nConnection: close\r\n\r\n",
            String(ReaderNet.requestBytes("GET", "/api/status", e), Charsets.ISO_8859_1),
        )
        assertEquals(
            "POST /mkdir HTTP/1.0\r\nHost: 10.0.5.219:8080\r\nUser-Agent: Facsimile\r\nConnection: close\r\n" +
                "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: 21\r\n\r\nname=plugins&path=%2F",
            String(ReaderNet.requestBytes("POST", "/mkdir", ReaderNet.Endpoint("10.0.5.219", 8080), "application/x-www-form-urlencoded", "name=plugins&path=%2F".toByteArray()), Charsets.ISO_8859_1),
        )
    }

    @Test
    fun parsesAnswers() {
        val plain = ReaderNet.parseResponse("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nokEXTRA".toByteArray())
        assertEquals(200, plain.status)
        assertEquals("ok", plain.text)
        val chunked = ReaderNet.parseResponse("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n{\"a\"\r\n3\r\n:1}\r\n0\r\n\r\n".toByteArray())
        assertEquals("{\"a\":1}", chunked.text)
        assertEquals(400, ReaderNet.parseResponse("HTTP/1.0 400 Bad Request\r\n\r\nexists".toByteArray()).status)
    }

    /** Against a local server: the request arrives as sent, the answer comes back whole. */
    @Test
    fun talksToAServer() {
        ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { server ->
            var got = ByteArray(0)
            val body = "x".repeat(5000).toByteArray()
            val expected = ReaderNet.requestBytes("POST", "/upload?path=/plugins/facsimile&overwrite=1", ReaderNet.Endpoint("10.0.5.219"), "multipart/form-data; boundary=b", body)
            val t = thread {
                server.accept().use { s ->
                    val input = s.getInputStream()
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(1024)
                    while (out.size() < expected.size) {
                        val n = input.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                    }
                    got = out.toByteArray()
                    // Leaves the socket open: the client stops at Content-Length.
                    s.getOutputStream().write("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 8\r\n\r\nuploaded".toByteArray())
                    s.getOutputStream().flush()
                    Thread.sleep(500)
                }
            }
            val r = ReaderNet.send(
                Socket(), InetSocketAddress(InetAddress.getLoopbackAddress(), server.localPort), ReaderNet.Endpoint("10.0.5.219"),
                "POST", "/upload?path=/plugins/facsimile&overwrite=1", "multipart/form-data; boundary=b", body,
                readMs = 300,
            )
            t.join()
            assertArrayEquals(expected, got)
            assertEquals(200, r.status)
            assertEquals("uploaded", r.text)
        }
    }
}
