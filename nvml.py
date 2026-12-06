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
# be useful, but WITHOUT ANY WARRANTY; without even the
# implied warranty of MERCHANTABILITY or FITNESS FOR
# A PARTICULAR PURPOSE.
#
# See the GNU General Public License for more details.

import ctypes as c


class NVML:

    def __init__(self, index=0):
        self.lib = c.CDLL("libnvidia-ml.so.1")
        self.lib.nvmlErrorString.restype = c.c_char_p

        self.check(self.lib.nvmlInit_v2())

        try:
            self.gpu = c.c_void_p()

            self.check(
                self.lib.nvmlDeviceGetHandleByIndex_v2(
                    c.c_uint(index),
                    c.byref(self.gpu)
                )
            )
        except Exception:
            self.close()
            raise

    def check(self, result):
        if result != 0:
            message = self.lib.nvmlErrorString(result)
            raise RuntimeError(message.decode())

    def close(self):
        self.check(self.lib.nvmlShutdown())

    def get_name(self):
        name = c.create_string_buffer(96)

        self.check(
            self.lib.nvmlDeviceGetName(
                self.gpu,
                name,
                c.c_uint(len(name))
            )
        )

        return name.value.decode()

    def get_core_offset(self):
        offset = c.c_int()

        self.check(
            self.lib.nvmlDeviceGetGpcClkVfOffset(
                self.gpu,
                c.byref(offset)
            )
        )

        return offset.value

    def get_memory_offset(self):
        offset = c.c_int()

        self.check(
            self.lib.nvmlDeviceGetMemClkVfOffset(
                self.gpu,
                c.byref(offset)
            )
        )

        return offset.value

    def get_core_limits(self):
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
        minimum, maximum = self.get_core_limits()

        if not minimum <= value <= maximum:
            raise ValueError(
                f"GPU-Offset muss zwischen "
                f"{minimum} und {maximum} MHz liegen."
            )

        self.check(
            self.lib.nvmlDeviceSetGpcClkVfOffset(
                self.gpu,
                c.c_int(value)
            )
        )

        return self.get_core_offset()

    def set_memory_offset(self, value):
        minimum, maximum = self.get_memory_limits()

        if not minimum <= value <= maximum:
            raise ValueError(
                f"VRAM-Offset muss zwischen "
                f"{minimum} und {maximum} MHz liegen."
            )

        self.check(
            self.lib.nvmlDeviceSetMemClkVfOffset(
                self.gpu,
                c.c_int(value)
            )
        )

        return self.get_memory_offset()

    def reset_offsets(self):
        core = self.set_core_offset(0)
        memory = self.set_memory_offset(0)

        return core, memory
