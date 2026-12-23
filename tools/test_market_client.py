import struct
import unittest
from unittest.mock import Mock, patch

from market_client import GovernorClient


class OrderEncodingTests(unittest.TestCase):
    def send(self, client, side, kind):
        return client.send_order(1, "TEST", "AAPL", side, kind, 123.5, 2)

    def test_disconnected_send_does_not_report_bytes_or_consume_sequence(self):
        client = GovernorClient()
        with self.assertRaisesRegex(RuntimeError, "not connected"):
            self.send(client, "BUY", "LIMIT")
        self.assertEqual(client.seq, 0)
        client.sock = Mock()
        self.send(client, "BUY", "LIMIT")
        self.assertEqual(client.seq, 1)
        client.sock.sendall.assert_called_once()

    def test_failed_connect_closes_socket_and_retry_keeps_live_connection(self):
        failed = Mock()
        failed.connect.side_effect = OSError("unavailable")
        ready = Mock()
        client = GovernorClient()
        with patch("market_client.socket.socket", side_effect=[failed, ready]) as factory:
            client.connect()
            self.assertIsNone(client.sock)
            failed.close.assert_called_once_with()
            client.connect()
            self.assertIs(client.sock, ready)
            client.connect()
            self.assertEqual(factory.call_count, 2)
            ready.close.assert_not_called()
            client.close()
            ready.close.assert_called_once_with()

    def test_unknown_values_never_encode_and_send_a_different_order(self):
        for side, kind, label in (
            ("BYU", "LIMIT", "side"),
            ("BUY", "STOP", "order type"),
        ):
            with self.subTest(side=side, kind=kind):
                client = GovernorClient()
                client.sock = Mock()
                with self.assertRaisesRegex(ValueError, label):
                    self.send(client, side, kind)
                client.sock.sendall.assert_not_called()
                self.assertEqual(client.seq, 0)

    def test_decimal_prices_do_not_drop_a_tick_to_binary_rounding(self):
        client = GovernorClient()
        client.sock = Mock()
        for price, expected in ((1.13, 113_000_000), (0.000000019, 1), (0.0, 0)):
            with self.subTest(price=price):
                client.send_order(1, "TEST", "AAPL", "BUY", "LIMIT", price, 2)
                (payload,) = client.sock.sendall.call_args.args
                fields = struct.unpack(">QQ16s8sQBBBQQ", payload[2:])
                self.assertEqual(fields[-2], expected)

    def test_valid_orders_keep_the_existing_wire_values(self):
        client = GovernorClient()
        client.sock = Mock()
        for seq, side, kind, codes in (
            (1, "buy", "limit", (1, 2, 1)),
            (2, "SELL", "MARKET", (2, 1, 1)),
        ):
            length = self.send(client, side, kind)
            (payload,) = client.sock.sendall.call_args.args
            self.assertEqual(length, len(payload))
            self.assertEqual(payload[:2], b"G\x01")
            fields = struct.unpack(">QQ16s8sQBBBQQ", payload[2:])
            self.assertEqual(fields[0], seq)
            self.assertEqual(fields[5:8], codes)
            self.assertEqual(fields[8:], (12_350_000_000, 2))


if __name__ == "__main__":
    unittest.main()
