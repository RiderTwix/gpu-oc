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

    def _bind(self, name, argtypes, restype=c.c_int):
        try:
            function = getattr(self.lib, name)
        except AttributeError as error:
            raise NVMLError(
                f"Required NVML function is unavailable: {name}"
            ) from error

        function.argtypes = argtypes
        function.restype = restype

    def _configure_functions(self):
        device = c.c_void_p
        int_ptr = c.POINTER(c.c_int)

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

        self._bind(
            "nvmlDeviceGetGpcClkVfOffset",
            [device, int_ptr]
        )

        self._bind(
            "nvmlDeviceGetMemClkVfOffset",
            [device, int_ptr]
        )

        self._bind(
            "nvmlDeviceGetGpcClkMinMaxVfOffset",
            [device, int_ptr, int_ptr]
        )

        self._bind(
            "nvmlDeviceGetMemClkMinMaxVfOffset",
            [device, int_ptr, int_ptr]
        )

        self._bind(
            "nvmlDeviceSetGpcClkVfOffset",
            [device, c.c_int]
        )

        self._bind(
            "nvmlDeviceSetMemClkVfOffset",
            [device, c.c_int]
        )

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

    def get_core_offset(self):
        self._ensure_gpu()

        offset = c.c_int()

        self.check(
            self.lib.nvmlDeviceGetGpcClkVfOffset(
                self.gpu,
                c.byref(offset)
            )
        )

        return offset.value

    def get_memory_offset(self):
        self._ensure_gpu()

        offset = c.c_int()

        self.check(
            self.lib.nvmlDeviceGetMemClkVfOffset(
                self.gpu,
                c.byref(offset)
            )
        )

        return offset.value

    def get_core_limits(self):
        self._ensure_gpu()

        minimum = c.c_int()
        maximum = c.c_int()

        self.check(
            self.lib.nvmlDeviceGetGpcClkMinMaxVfOffset(
                self.gpu,
                c.byref(minimum),
                c.byref(maximum)
            )
        )

        return minimum.value, maximum.value

    def get_memory_limits(self):
        self._ensure_gpu()

        minimum = c.c_int()
        maximum = c.c_int()

        self.check(
            self.lib.nvmlDeviceGetMemClkMinMaxVfOffset(
                self.gpu,
                c.byref(minimum),
                c.byref(maximum)
            )
        )

        return minimum.value, maximum.value

    def set_core_offset(self, value):
        self._ensure_gpu()
        self._validate_offset(value)

        minimum, maximum = self.get_core_limits()

        if not minimum <= value <= maximum:
            raise ValueError(
                f"GPU core offset must be between "
                f"{minimum} and {maximum} MHz."
            )

        self.check(
            self.lib.nvmlDeviceSetGpcClkVfOffset(
                self.gpu,
                c.c_int(value)
            )
        )

        return self.get_core_offset()

    def set_memory_offset(self, value):
        self._ensure_gpu()
        self._validate_offset(value)

        minimum, maximum = self.get_memory_limits()

        if not minimum <= value <= maximum:
            raise ValueError(
                f"Memory offset must be between "
                f"{minimum} and {maximum} MHz."
            )

        self.check(
            self.lib.nvmlDeviceSetMemClkVfOffset(
                self.gpu,
                c.c_int(value)
            )
        )

        return self.get_memory_offset()

    def get_current_clocks(self):
        """Return sampled graphics and memory clocks in MHz."""
        self._ensure_gpu()
        clocks = []
        for clock_type in (0, 2):  # NVML_CLOCK_GRAPHICS, NVML_CLOCK_MEM
            value = c.c_uint()
            self.check(self.lib.nvmlDeviceGetClockInfo(
                self.gpu, clock_type, c.byref(value)))
            clocks.append(value.value)
        return tuple(clocks)

    def apply_core_offset(self, value):
        return self._apply_verified(("GPU core", value, self.get_core_limits,
                                     self.get_core_offset, self.set_core_offset))[0]

    def apply_memory_offset(self, value):
        return self._apply_verified(("Memory", value, self.get_memory_limits,
                                     self.get_memory_offset, self.set_memory_offset))[0]

    def apply_offsets(self, core, memory):
        """Validate both offsets before starting the transaction."""
        return self._apply_verified(
            ("GPU core", core, self.get_core_limits, self.get_core_offset, self.set_core_offset),
            ("Memory", memory, self.get_memory_limits, self.get_memory_offset, self.set_memory_offset),
        )

    def _apply_verified(self, *changes):
        """Verify requested offsets and attempt rollback on failure.

        NVML writes are not atomic. External writers must not modify the GPU
        concurrently. A failed write may have changed hardware state.
        """
        self._ensure_gpu()
        labels, requested, limit_queries, getters, setters = zip(*changes)
        for value in requested:
            self._validate_offset(value)
        for label, value, query in zip(labels, requested, limit_queries):
            limits = query()
            if not limits[0] <= value <= limits[1]:
                raise ValueError(f"{label} offset must be between {limits[0]} and {limits[1]} MHz.")
        previous = tuple(get() for get in getters)
        logger.info("Offset transaction: previous=%s requested=%s", previous, requested)
        attempted = []
        try:
            for i, value in enumerate(requested):
                if value != previous[i]:
                    attempted.append(i)  # Record before writing, even if it fails.
                    setters[i](value)
            actual = tuple(get() for get in getters)
            if actual != requested:
                raise NVMLError(f"Verification mismatch: expected {requested}, got {actual}.")
            return actual
        except (Exception, KeyboardInterrupt) as error:
            logger.error("Offset transaction failed: %s", error)
            # Restore in reverse order. Skip writes when readback already matches.
            for i in reversed(attempted):
                try:
                    try:
                        unchanged = getters[i]() == previous[i]
                    except Exception:
                        unchanged = False
                    if not unchanged:
                        setters[i](previous[i])
                except Exception as rollback_error:
                    logger.error("Rollback write failed: %s", rollback_error)
            try:
                restored = tuple(get() for get in getters)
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
