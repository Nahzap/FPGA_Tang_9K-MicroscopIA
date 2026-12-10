"""Thin serial port wrapper for Lab 206 (115200 8N1)."""

from __future__ import annotations

import time
from typing import Optional

try:
    import serial
except ImportError:  # pragma: no cover
    serial = None  # type: ignore


class SerialLink:
    def __init__(
        self,
        port: str = "COM4",
        baud: int = 115200,
        read_timeout: float = 0.2,
        write_timeout: float = 3.0,
    ):
        self.port = port
        self.baud = baud
        self.read_timeout = read_timeout
        self.write_timeout = write_timeout
        self._ser: Optional["serial.Serial"] = None

    @property
    def is_open(self) -> bool:
        return bool(self._ser and self._ser.is_open)

    def open(self) -> None:
        if serial is None:
            raise RuntimeError("pyserial is required: pip install pyserial")
        if self.is_open:
            return
        last: Optional[Exception] = None
        for attempt in range(1, 9):
            try:
                ser = serial.Serial()
                ser.port = self.port
                ser.baudrate = self.baud
                ser.bytesize = serial.EIGHTBITS
                ser.parity = serial.PARITY_NONE
                ser.stopbits = serial.STOPBITS_ONE
                ser.timeout = self.read_timeout
                ser.write_timeout = self.write_timeout
                ser.dtr = True
                ser.open()
                self._ser = ser
                return
            except Exception as exc:  # noqa: BLE001 — retry any open failure
                last = exc
                time.sleep(0.12 * attempt)
        raise RuntimeError(f"cannot open {self.port}: {last}")

    def close(self) -> None:
        if self._ser is not None:
            try:
                if self._ser.is_open:
                    self._ser.close()
            finally:
                self._ser = None

    def write_line(self, cmd: str) -> None:
        if not self.is_open or self._ser is None:
            raise RuntimeError("serial port not open")
        payload = (cmd.strip() + "\n").encode("ascii", errors="ignore")
        self._ser.write(payload)
        self._ser.flush()

    def readline(self) -> str:
        if not self.is_open or self._ser is None:
            raise RuntimeError("serial port not open")
        raw = self._ser.readline()
        if not raw:
            return ""
        return raw.decode("ascii", errors="ignore").strip()

    def discard_input(self) -> None:
        if self.is_open and self._ser is not None:
            try:
                self._ser.reset_input_buffer()
            except Exception:  # noqa: BLE001
                pass
