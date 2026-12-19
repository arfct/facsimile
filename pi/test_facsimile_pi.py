"""The Pi client's printer code against the Android app's byte vectors.

Each case is copied from android/app/src/test/java/com/artifact/facsimile:
RasterJobsTest, FastPrintingTest and NetPrinterTest. Run: python3 -m unittest
"""

import socket
import threading
import unittest

import facsimile_pi as f


def b(*xs: int) -> bytes:
    return bytes(xs)


class Jobs(unittest.TestCase):
    def test_nt861_legacy_job_is_cut(self):
        # RasterJobsTest.nt861JobIsScaledAndCut, after scaling: three rows of 72 bytes.
        top = b(0xC0) + bytes(71)
        bottom = bytes(71) + b(0x01)
        expected = b(0x1B, 0x40, 0x1D, 0x76, 0x30, 0x00, 0x48, 0x00, 0x03, 0x00) + top + top + bottom + \
            b(0x1B, 0x64, 0x03, 0x1D, 0x56, 0x42, 0x00)
        self.assertEqual(expected, f.EscPos.job(top + top + bottom, 3, f.PROFILES["nt861"], bands=False))

    def test_blocks_are_at_most_255_lines(self):
        body = f.EscPos.raster(bytes(48 * 256), 48, 256)
        self.assertEqual(8 + 48 * 255 + 8 + 48, len(body))
        self.assertEqual(b(0x1D, 0x76, 0x30, 0x00, 0x30, 0x00, 0xFF, 0x00), body[:8])
        second = 8 + 48 * 255
        self.assertEqual(b(0x1D, 0x76, 0x30, 0x00, 0x30, 0x00, 0x01, 0x00), body[second:second + 8])

    def test_band_rows_fit_the_buffer(self):
        self.assertEqual(904, f.EscPos.band_rows(72))
        self.assertEqual(1016, f.EscPos.band_rows(64))
        self.assertEqual(1360, f.EscPos.band_rows(48))
        self.assertEqual(8, f.EscPos.band_rows(72, buffer_bytes=100))

    def test_stored_bands_are_byte_exact(self):
        rows = b(0xFF, 0x00, 0x80, 0x01, 0xAA, 0x55)
        expected = (
            b(0x1D, 0x28, 0x4C, 0x0E, 0x00, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x10, 0x00, 0x02, 0x00)
            + b(0xFF, 0x00, 0x80, 0x01) + b(0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32)
            + b(0x1D, 0x28, 0x4C, 0x0C, 0x00, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x10, 0x00, 0x01, 0x00)
            + b(0xAA, 0x55) + b(0x1D, 0x28, 0x4C, 0x02, 0x00, 0x30, 0x32)
        )
        self.assertEqual(expected, f.EscPos.stored_bands(rows, 2, 3, band_rows=2))

    def test_a_full_nt861_band_header(self):
        job = f.EscPos.stored_bands(bytes(72 * 1000), 72, 1000)
        self.assertEqual(b(0x1D, 0x28, 0x4C, 0x4A, 0xFE, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0x88, 0x03), job[:15])
        second = 15 + 904 * 72 + 7
        self.assertEqual(f.EscPos.PRINT_STORED, job[second - 7:second])
        self.assertEqual(b(0x1D, 0x28, 0x4C, 0x0A, 0x1B, 0x30, 0x70, 0x30, 0x01, 0x01, 0x31, 0x40, 0x02, 0x60, 0x00), job[second:second + 15])
        self.assertEqual(2 * (15 + 7) + 1000 * 72, len(job))

    def test_rotate_turns_the_image_180(self):
        # The leftmost dot of the top row becomes the rightmost of the bottom row.
        rows = b(0x80, 0x00, 0x00, 0x00)
        self.assertEqual(b(0x00, 0x00, 0x00, 0x01), f.EscPos.rotate180(rows, 2, 2))

    def test_nt861_rotates_and_stores_bands_by_default(self):
        rows = b(0x80) + bytes(71)
        job = f.job_for(rows, 1, f.PROFILES["nt861"], {})
        self.assertEqual(b(0x1B, 0x40, 0x1D, 0x28, 0x4C), job[:5])
        self.assertEqual(b(0x01), job[2 + 15 + 71:2 + 15 + 72])
        self.assertFalse(f.PROFILES["escpos80"].rotates)

    def test_tmm30iii_cuts_rotates_and_never_beeps(self):
        # docs/plans/2026-12-18-epson-tm-m30iii.md: CUT on, BEEP set, no ESC B; GS v 0 unless STORE THEN PRINT.
        p = f.PROFILES["tmm30iii"]
        self.assertEqual((576, "TM-M30III"), (p.dots, p.name))
        self.assertTrue(p.rotates)
        rows = b(0x80) + bytes(71)
        job = f.job_for(rows, 1, p, {"cut": True, "beep": True})
        self.assertNotIn(b(0x1B, 0x42), job)
        self.assertEqual(b(0x1B, 0x40, 0x1D, 0x76, 0x30), job[:5])
        self.assertTrue(job.endswith(f.EscPos.RECEIPT_FOOTER))
        self.assertNotIn(b(0x1B, 0x42), f.EscPos.job(rows, 1, p, beep=True))
        self.assertEqual(b(0x1B, 0x40, 0x1D, 0x28, 0x4C), f.job_for(rows, 1, p, {"bands": True})[:5])
        # The NT-861 still beeps.
        self.assertTrue(f.job_for(rows, 1, f.PROFILES["nt861"], {"beep": True}).endswith(f.EscPos.BEEP))

    def test_58mm_does_not_cut(self):
        job = f.EscPos.job(bytes(48), 1, f.PROFILES["escpos58"])
        self.assertEqual(f.EscPos.RECEIPT_FOOTER_NO_CUT, job[-3:])


class Network(unittest.TestCase):
    def test_status_parses(self):
        self.assertEqual("ONLINE", f.parse_status(b(0x16)))
        self.assertEqual("ONLINE", f.parse_status(b(0x12)))
        self.assertEqual("OFFLINE", f.parse_status(b(0x1E)))
        self.assertEqual("OFFLINE", f.parse_status(b(0x1A)))
        self.assertEqual("NO STATUS", f.parse_status(b()))
        self.assertEqual("NO STATUS", f.parse_status(b(0x00, 0xFF)))

    def test_identity_parses(self):
        self.assertEqual("ZYWELL", f.parse_identity(b"_ZYWELL\x00"))
        self.assertEqual("P80-Serials", f.parse_identity(b"P80-Serials"))
        self.assertEqual("P80-Serials", f.parse_identity(b" P80-Serials\r\n"))
        self.assertIsNone(f.parse_identity(b""))
        self.assertIsNone(f.parse_identity(b"_\x00"))
        self.assertEqual("nt861", f.profile_for("ZYWELL", None))
        self.assertEqual("nt861", f.profile_for(None, "P80-Serials"))
        self.assertEqual("escpos80", f.profile_for(None, None))
        self.assertEqual("escpos80", f.profile_for("EPSON", "TM-T20"))
        self.assertEqual("tmm30iii", f.profile_for("EPSON", "TM-m30III"))
        self.assertEqual("tmm30iii", f.profile_for("EPSON", "TM-m30III-H"))
        self.assertEqual("nt861", f.profile_for("ZYWELL", "P80-Serials"))

    def test_a_fake_epson_is_the_tmm30iii(self):
        # A printer on TCP answering DLE EOT 1, GS I 66 and GS I 67 as a TM-m30III.
        replies = {f.STATUS_REQUEST: b(0x16), f.MAKER_REQUEST: b"_EPSON\x00", f.MODEL_REQUEST: b"_TM-m30III\x00"}
        server = socket.socket()
        server.bind(("127.0.0.1", 0))
        server.listen(1)
        port = server.getsockname()[1]

        def serve():
            conn, _ = server.accept()
            with conn:
                buf = b""
                while True:
                    data = conn.recv(64)
                    if not data:
                        return
                    buf += data
                    for q, r in replies.items():
                        if buf.startswith(q):
                            conn.sendall(r)
                            buf = buf[len(q):]

        t = threading.Thread(target=serve, daemon=True)
        t.start()
        try:
            status, maker, model = f.NetworkPrinter(f"127.0.0.1:{port}").identify()
        finally:
            server.close()
        self.assertEqual(("ONLINE", "EPSON", "TM-m30III"), (status, maker, model))
        self.assertEqual("tmm30iii", f.profile_for(maker, model))

    def test_addresses_parse(self):
        self.assertEqual(("10.0.5.35", 9100), f.parse_address("10.0.5.35"))
        self.assertEqual(("10.0.5.35", 9101), f.parse_address(" 10.0.5.35:9101 "))
        self.assertEqual(("printer.local", 9100), f.parse_address("printer.local"))
        self.assertEqual(("fe80::1", 9100), f.parse_address("fe80::1"))
        self.assertEqual(("fe80::1", 9200), f.parse_address("[fe80::1]:9200"))
        for bad in ("", "10.0.5.35:0", "10.0.5.35:70000", "10.0.5.35:abc", ":9100", "http://10.0.5.35"):
            self.assertIsNone(f.parse_address(bad), bad)


if __name__ == "__main__":
    unittest.main()
