"""Guard the never-tested session-transport mechanics of terminal.py.

The members guarded here — ``Session._send_frame``, ``Session._pump``,
``Session._keepalive`` and ``await_prompt`` — are the websocket plumbing
``test_manager_terminal.py`` leaves alone. Everything runs offline: a fake
websocket drives the reader and keepalive threads (its ``recv`` blocks on a
queue and ends by raising ``websocket.WebSocketError``, so no stray
reader-thread exceptions), and a fake session drives ``await_prompt``.
"""

import queue
import socket
import threading
import time
import unittest

from supermox_manager import api
from supermox_manager.ops import terminal, websocket


class FakeWs:
    """Thread-safe fake websocket: records sends, feeds recv().

    ``sent`` collects ``(payload, opcode)`` pairs in order. ``recv`` waits
    on a queue: scripted payloads come out as text frames; with
    ``drain_raises`` the queued ``error`` fires as soon as the payloads run
    out, otherwise ``recv`` blocks until ``close()`` (called by
    ``Session.close``) and then ends with the closing error, so the reader
    thread stops cleanly instead of raising in a stray thread.
    """

    def __init__(self, payloads=(), error=None, drain_raises=False):
        self.sent = []
        self.closed = False
        self._frames = queue.Queue()
        self._lock = threading.Lock()
        self._done = threading.Event()
        self._error = error if error is not None else websocket.WebSocketError("gone")
        self._drain_raises = drain_raises
        for payload in payloads:
            self._frames.put(payload)

    def send(self, data, opcode=0x2, chunk=0):
        with self._lock:
            self.sent.append((data, opcode))

    def recv(self):
        while True:
            try:
                payload = self._frames.get(timeout=0.05)
            except queue.Empty:
                if self._drain_raises or self._done.is_set():
                    raise self._error
                continue
            return 0x1, payload

    def close(self):
        self.closed = True
        self._done.set()


class TimeoutThenPayloadWs:
    """A quiet socket: recv raises socket.timeout once, then delivers."""

    def __init__(self, payload):
        self.payload = payload
        self.calls = 0
        self.closed = False

    def send(self, data, opcode=0x2, chunk=0):
        pass

    def recv(self):
        self.calls += 1
        if self.calls == 1:
            raise socket.timeout
        if self.calls == 2:
            return 0x1, self.payload
        raise websocket.WebSocketError("gone")

    def close(self):
        self.closed = True


class FakeSession:
    """Stands in for a Session in await_prompt: recv returns scripted chunks."""

    def __init__(self, chunks):
        self._chunks = list(chunks)

    def recv(self, timeout=None):
        if self._chunks:
            return self._chunks.pop(0)
        return None


def open_fake_session(ws):
    session = terminal.Session(ws, "pve")
    return session


class SendFrame(unittest.TestCase):
    def test_str_is_encoded_utf8_and_bytes_pass_through(self):
        ws = FakeWs()
        session = open_fake_session(ws)
        self.addCleanup(session.close)
        session._send_frame("hello")
        session._send_frame(b"raw")
        self.assertEqual(ws.sent, [(b"hello", 1), (b"raw", 1)])

    def test_send_after_close_raises_the_closed_message(self):
        ws = FakeWs()
        session = open_fake_session(ws)
        session.close()
        with self.assertRaises(api.APIError) as caught:
            session._send_frame("x")
        self.assertEqual(str(caught.exception),
                         "This terminal session is closed.")


class Pump(unittest.TestCase):
    def test_payloads_in_order_then_none_once_the_ws_errors(self):
        ws = FakeWs([b"line1", b"line2"],
                    error=websocket.WebSocketError("gone"), drain_raises=True)
        session = open_fake_session(ws)
        self.addCleanup(session.close)
        self.assertEqual(session.recv(timeout=1), b"line1")
        self.assertEqual(session.recv(timeout=1), b"line2")
        self.assertIsNone(session.recv(timeout=1))
        self.assertFalse(session.alive)

    def test_a_socket_timeout_is_ignored_not_fatal(self):
        ws = TimeoutThenPayloadWs(b"payload")
        session = open_fake_session(ws)
        self.addCleanup(session.close)
        # the first ws.recv() raised socket.timeout; the reader loop must
        # continue and still deliver the payload that follows it.
        self.assertEqual(session.recv(timeout=1), b"payload")


class Keepalive(unittest.TestCase):
    def test_keepalive_frame_reaches_the_ws_while_the_session_is_open(self):
        original = terminal.KEEPALIVE_SECONDS
        terminal.KEEPALIVE_SECONDS = 0.05
        try:
            ws = FakeWs()
            session = open_fake_session(ws)
            try:
                deadline = time.time() + 5
                while time.time() < deadline:
                    with ws._lock:
                        frames = list(ws.sent)
                    if (b"2", 1) in frames:
                        break
                    time.sleep(0.02)
                self.assertIn((b"2", 1), frames)
            finally:
                session.close()
        finally:
            terminal.KEEPALIVE_SECONDS = original


class AwaitPrompt(unittest.TestCase):
    def test_banner_ending_in_dollar_prompt_returns_it(self):
        session = FakeSession([b"banner\r\nuser@host:~$ "])
        self.assertEqual(terminal.await_prompt(session, limit=1),
                         b"banner\r\nuser@host:~$ ")

    def test_prompt_ending_in_hash_returns_it(self):
        session = FakeSession([b"root# "])
        self.assertEqual(terminal.await_prompt(session, limit=1), b"root# ")

    def test_empty_chunk_ignored_then_none_returns_collected(self):
        session = FakeSession([b"hello", b""])
        self.assertEqual(terminal.await_prompt(session, limit=1), b"hello")


if __name__ == "__main__":
    unittest.main()
