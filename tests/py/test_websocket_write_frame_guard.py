"""Guard the never-tested ``WebSocket._write_frame`` of ops/websocket.py.

``_write_frame`` is the single writer that serialises every outbound
websocket frame: it takes the websocket instance lock and pushes the
frame bytes through ``sock.sendall`` unchanged. Everything else in the
module (``WebSocket``, ``FrameDecoder``, ``encode_frame``, ``mask``,
``accept_token`` and ``send``) is covered by
``test_manager_websocket.py``; this file only pins the two ``_write_frame``
rules, measured at the tip:

* the frame object given to ``_write_frame`` goes out exactly once,
  unchanged, through ``sock.sendall``;
* the write happens inside the instance lock: the lock is entered
  before ``sendall`` runs and released after it returns.

Everything runs offline with fake sock and fake lock objects: no real
socket, no TLS, no network, no threading race. The production
constructor keeps a real ``threading.Lock``; the tests replace only the
instance attribute to observe the enter/exit around the write.
"""

import threading
import unittest

from supermox_manager.ops import websocket


class FakeSock:
    """Minimal socket stand-in: records every sendall payload in order.

    ``events`` (shared with the fake lock) appends ``"sendall"`` when
    ``sendall`` runs, so the order of lock and write can be checked.

    ``fileno``/``getpeername`` exist because the real ``WebSocket``
    constructor reads them through ``_describe``: a real socket always has
    them, so the fake must too. ``fileno()`` reports an open fd (7) and
    ``getpeername`` raises ``OSError``, so ``_describe`` comes out
    ``"fd=7 peer=?"``. The closed-fd path (``fileno() < 0`` ->
    ``"fd=closed peer=?"``) is covered by the ``_describe`` tolerance in
    ``ops/websocket.py`` (xx11) and the detached-socket case in
    ``test_manager_websocket.py``.
    """

    def __init__(self, events=None):
        self.sent = []
        self._events = events

    def fileno(self):
        return 7

    def getpeername(self):
        raise OSError

    def recv(self, count):
        return b""

    def sendall(self, data):
        self.sent.append(data)
        if self._events is not None:
            self._events.append("sendall")


class FakeLock:
    """Context-manager stand-in recording enter/exit (optionally + events)."""

    def __init__(self, events=None):
        self.events = []
        self._shared = events

    def __enter__(self):
        self.events.append("enter")
        if self._shared is not None:
            self._shared.append("enter")

    def __exit__(self, *exc_info):
        self.events.append("exit")
        if self._shared is not None:
            self._shared.append("exit")


class WriteFrameGuardTests(unittest.TestCase):
    def test_constructor_keeps_real_threading_lock(self):
        # The default lock stays the real thing; tests below only replace
        # the instance attribute to observe who holds it when.
        ws = websocket.WebSocket(FakeSock())
        self.assertIsInstance(ws._lock, type(threading.Lock()))

    def test_write_frame_sends_frame_bytes_unchanged(self):
        sock = FakeSock()
        ws = websocket.WebSocket(sock)
        ws._lock = FakeLock()
        frame = websocket.encode_frame(b"hi", 0x2, b"1234")
        ws._write_frame(frame)
        self.assertEqual(len(sock.sent), 1)
        self.assertIs(sock.sent[0], frame)
        self.assertEqual(sock.sent[0], b"\x82\x821234Y[")

    def test_write_frame_holds_instance_lock_around_write(self):
        events = []
        sock = FakeSock(events=events)
        ws = websocket.WebSocket(sock)
        lock = FakeLock(events=events)
        ws._lock = lock
        ws._write_frame(websocket.encode_frame(b"hi", 0x2, b"1234"))
        self.assertEqual(lock.events, ["enter", "exit"])
        self.assertEqual(events, ["enter", "sendall", "exit"])


if __name__ == "__main__":
    unittest.main()
