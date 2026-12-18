# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 jo3
#
# gpu-oc - NVIDIA GPU Overclocking Tool
#
# This program is free software: you can redistribute it
# and/or modify it under the terms of the GNU General
# Public License as published by the Free Software
# Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will
# be useful, but WITHOUT ANY WARRANTY; without even
# the implied warranty of MERCHANTABILITY or FITNESS FOR
# A PARTICULAR PURPOSE.
#
# See the GNU General Public License for more details.

"""NVML bindings and verified clock-offset transactions."""

import ctypes as c
import logging
import re


logger = logging.getLogger(__name__)

C_INT_BITS = c.sizeof(c.c_int) * 8
C_INT_MIN = -(2 ** (C_INT_BITS - 1))
C_INT_MAX = 2 ** (C_INT_BITS - 1) - 1

C_UINT_BITS = c.sizeof(c.c_uint) * 8
C_UINT_MAX = 2 ** C_UINT_BITS - 1


NVML_CLOCK_GRAPHICS = 0
NVML_CLOCK_MEM = 2
NVML_PSTATE_0 = 0


class _ClockOffset(c.Structure):
    """NVML nvmlClockOffset_v1_t, with signed MHz values."""

    _fields_ = [
        ("version", c.c_uint),
        ("type", c.c_uint),
        ("pstate", c.c_uint),
        ("clockOffsetMHz", c.c_int),
        ("minClockOffsetMHz", c.c_int),
        ("maxClockOffsetMHz", c.c_int),
    ]


_CLOCK_OFFSET_V1 = (1 << 24) | c.sizeof(_ClockOffset)


class NVMLError(RuntimeError):

    def __init__(self, message, code=None):
        super().__init__(message)
        self.code = code


class NVML:
    """Manage an NVML session and a selected NVIDIA GPU."""

    def __init__(self, index=0, *, uuid=None, enumerate_only=False):
        self._initialized = False
        self.gpu = None

        self._validate_index(index)
        if uuid is not None:
            self._validate_uuid(uuid)
            if index != 0 or enumerate_only:
                raise ValueError("Conflicting GPU selection.")

        try:
            self.lib = c.CDLL("libnvidia-ml.so.1")
        except OSError as error:
            raise NVMLError(
                f"Unable to load NVIDIA NVML library: {error}"
            ) from error

        self._configure_functions()

        self.check(self.lib.nvmlInit_v2())
        self._initialized = True

        try:
            if not enumerate_only:
                self.gpu = c.c_void_p()
                if uuid is None:
                    self.check(self.lib.nvmlDeviceGetHandleByIndex_v2(
                        c.c_uint(index), c.byref(self.gpu)))
                else:
                    self.check(self.lib.nvmlDeviceGetHandleByUUID(
                        uuid.encode("ascii"), c.byref(self.gpu)))
        except BaseException:
            self._cleanup_after_error()
            raise

    def __enter__(self):
        self._ensure_initialized()
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        if exc_type is None:
            self.close()
        else:
            self._cleanup_after_error()

        return False

    def _cleanup_after_error(self):
        try:
            self.close()
        except Exception as error:
            logger.error(
                "NVML cleanup failed: %s",
                error
            )

    def _ensure_initialized(self):
        if not self._initialized:
            raise NVMLError(
                "NVML session is not initialized or already closed."
            )

    def _bind(self, name, argtypes, restype=c.c_int, *, optional=False):
        try:
            function = getattr(self.lib, name)
        except AttributeError as error:
            if optional:
                return None
            raise NVMLError(
                f"Required NVML function is unavailable: {name}"
            ) from error

        function.argtypes = argtypes
        function.restype = restype
        return function

    def _configure_functions(self):
        device = c.c_void_p

        self._bind("nvmlDeviceGetClockInfo", [device, c.c_int, c.POINTER(c.c_uint)])
        self._bind("nvmlDeviceGetCount_v2", [c.POINTER(c.c_uint)])
        self._bind("nvmlDeviceGetHandleByUUID", [c.c_char_p, c.POINTER(device)])
        self._bind("nvmlDeviceGetUUID", [device, c.POINTER(c.c_char), c.c_uint])

        self._bind("nvmlInit_v2", [])
        self._bind("nvmlShutdown", [])

        self._bind(
            "nvmlErrorString",
            [c.c_int],
            c.c_char_p
        )

        self._bind(
            "nvmlDeviceGetHandleByIndex_v2",
            [c.c_uint, c.POINTER(device)]
        )

        self._bind(
            "nvmlDeviceGetName",
            [device, c.POINTER(c.c_char), c.c_uint]
        )

        # Listing GPUs needs neither offset function. Reads need no setter.
        signature = [device, c.POINTER(_ClockOffset)]
        self._read_offsets = self._bind("nvmlDeviceGetClockOffsets", signature, optional=True)
        self._write_offsets = self._bind("nvmlDeviceSetClockOffsets", signature, optional=True)

    @staticmethod
    def _validate_index(index):
        if type(index) is not int:
            raise ValueError(
                "GPU index must be an integer."
            )

        if not 0 <= index <= C_UINT_MAX:
            raise ValueError(
                f"GPU index must be between "
                f"0 and {C_UINT_MAX}."
            )

    @staticmethod
    def _validate_offset(value):
        if type(value) is not int:
            raise ValueError(
                "Clock offset must be an integer."
            )

        if not C_INT_MIN <= value <= C_INT_MAX:
            raise ValueError(
                f"Clock offset exceeds the C integer range "
                f"({C_INT_MIN} to {C_INT_MAX})."
            )

    def check(self, result):
        if result != 0:
            message = self.lib.nvmlErrorString(result)

            if message is None:
                raise NVMLError(
                    f"Unknown NVML error: {result}",
                    code=result
                )

            raise NVMLError(
                message.decode(errors="replace"),
                code=result
            )

    def close(self):
        if not self._initialized:
            return

        self.check(self.lib.nvmlShutdown())

        self._initialized = False
        self.gpu = None

    @staticmethod
    def _validate_uuid(uuid):
        if not isinstance(uuid, str) or not re.fullmatch(
            r"GPU-[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", uuid
        ):
            raise ValueError("Expected a complete NVIDIA GPU UUID.")

    def _ensure_gpu(self):
        self._ensure_initialized()
        if self.gpu is None:
            raise NVMLError("No GPU selected.")

    def _device_string(self, function, handle):
        buffer = c.create_string_buffer(96)
        self.check(function(handle, buffer, c.c_uint(len(buffer))))
        return buffer.value.decode(errors="replace")

    def get_uuid(self):
        self._ensure_gpu()
        return self._device_string(self.lib.nvmlDeviceGetUUID, self.gpu)

    def list_devices(self):
        self._ensure_initialized()
        count = c.c_uint()
        self.check(self.lib.nvmlDeviceGetCount_v2(c.byref(count)))
        devices = []
        for index in range(count.value):
            handle = c.c_void_p()
            self.check(self.lib.nvmlDeviceGetHandleByIndex_v2(
                c.c_uint(index), c.byref(handle)))
            name = self._device_string(self.lib.nvmlDeviceGetName, handle)
            uuid = self._device_string(self.lib.nvmlDeviceGetUUID, handle)
            devices.append((index, name, uuid))
        return devices

    def get_name(self):
        self._ensure_gpu()

        name = c.create_string_buffer(96)

        self.check(
            self.lib.nvmlDeviceGetName(
                self.gpu,
                name,
                c.c_uint(len(name))
            )
        )

        return name.value.decode(errors="replace")

    def _offset_info(self, clock):
        """Read a fresh P0 snapshot. Other P-states may depend on the driver."""
        self._ensure_gpu()
        if self._read_offsets is None:
            raise NVMLError("This driver lacks nvmlDeviceGetClockOffsets.")
        info = _ClockOffset(_CLOCK_OFFSET_V1, clock, NVML_PSTATE_0)
        self.check(self._read_offsets(self.gpu, c.byref(info)))
        return info

    def get_core_offset(self):
        return self._offset_info(NVML_CLOCK_GRAPHICS).clockOffsetMHz

    def get_memory_offset(self):
        return self._offset_info(NVML_CLOCK_MEM).clockOffsetMHz

    def get_core_limits(self):
        info = self._offset_info(NVML_CLOCK_GRAPHICS)
        return info.minClockOffsetMHz, info.maxClockOffsetMHz

    def get_memory_limits(self):
        info = self._offset_info(NVML_CLOCK_MEM)
        return info.minClockOffsetMHz, info.maxClockOffsetMHz

    def _write_offset(self, clock, value):
        """Write a prevalidated target or the saved value during rollback."""
        request = _ClockOffset(_CLOCK_OFFSET_V1, clock, NVML_PSTATE_0, value)
        self.check(self._write_offsets(self.gpu, c.byref(request)))

    def get_current_clocks(self):
        """Return sampled graphics and memory clocks in MHz."""
        self._ensure_gpu()
        clocks = []
        for clock_type in (NVML_CLOCK_GRAPHICS, NVML_CLOCK_MEM):
            value = c.c_uint()
            self.check(self.lib.nvmlDeviceGetClockInfo(
                self.gpu, clock_type, c.byref(value)))
            clocks.append(value.value)
        return tuple(clocks)

    def apply_core_offset(self, value):
        return self._apply_verified((NVML_CLOCK_GRAPHICS, value))[0]

    def apply_memory_offset(self, value):
        return self._apply_verified((NVML_CLOCK_MEM, value))[0]

    # Keep both public names on the same verified path.
    set_core_offset = apply_core_offset
    set_memory_offset = apply_memory_offset

    def apply_offsets(self, core, memory):
        """Validate both offsets before starting the transaction."""
        return self._apply_verified((NVML_CLOCK_GRAPHICS, core), (NVML_CLOCK_MEM, memory))

    def _apply_verified(self, *changes):
        """Verify P0 offsets and attempt rollback on failure.

        NVML writes are not atomic. External writers must not modify the GPU
        concurrently. A failed write may have changed hardware state.
        """
        self._ensure_gpu()
        clocks, requested = zip(*changes)
        for value in requested:
            self._validate_offset(value)
        if self._write_offsets is None:
            raise NVMLError("This driver lacks nvmlDeviceSetClockOffsets.")

        # Validate both directions before writing. Restoration must still be
        # possible if a later read of the limits fails.
        snapshots = tuple(self._offset_info(clock) for clock in clocks)
        for (clock, value), info in zip(changes, snapshots):
            label = "GPU core" if clock == NVML_CLOCK_GRAPHICS else "Memory"
            low, high = info.minClockOffsetMHz, info.maxClockOffsetMHz
            if not low <= info.clockOffsetMHz <= high:
                raise NVMLError(f"{label} offset outside reported limits; cannot ensure rollback.")
            if not low <= value <= high:
                raise ValueError(f"{label} offset must be between {low} and {high} MHz.")
        previous = tuple(info.clockOffsetMHz for info in snapshots)

        def readback():
            return tuple(self._offset_info(clock).clockOffsetMHz for clock in clocks)

        logger.info("Offset transaction: previous=%s requested=%s", previous, requested)
        attempted = []
        try:
            for i, value in enumerate(requested):
                if value != previous[i]:
                    attempted.append(i)  # Record before writing, even if it fails.
                    self._write_offset(clocks[i], value)
                    # Stop before touching a second domain if this write failed silently.
                    if i + 1 < len(requested):
                        observed = self._offset_info(clocks[i]).clockOffsetMHz
                        if observed != value:
                            raise NVMLError(f"Verification mismatch: expected {value}, got {observed}.")
            actual = readback()
            if actual != requested:
                raise NVMLError(f"Verification mismatch: expected {requested}, got {actual}.")
            return actual
        except (Exception, KeyboardInterrupt) as error:
            logger.error("Offset transaction failed: %s", error)
            # Restore in reverse order. Skip writes when readback already matches.
            for i in reversed(attempted):
                try:
                    try:
                        unchanged = self._offset_info(clocks[i]).clockOffsetMHz == previous[i]
                    except Exception:
                        unchanged = False
                    if not unchanged:
                        self._write_offset(clocks[i], previous[i])
                except Exception as rollback_error:
                    logger.error("Rollback write failed: %s", rollback_error)
            try:
                restored = readback()
            except Exception as read_error:
                restored = None
                logger.error("Rollback readback failed: %s", read_error)
            code = getattr(error, "code", None)
            if restored != previous:
                raise NVMLError(f"{error}; rollback NOT verified (expected {previous}, got {restored}). Check GPU status immediately.", code) from error
            logger.info("Previous offsets verified: %s", previous)
            raise NVMLError(f"{error}; previous offsets verified.", code) from error

    def reset_offsets(self):
        """Reset both offsets using the same verified transaction."""
        return self.apply_offsets(0, 0)
