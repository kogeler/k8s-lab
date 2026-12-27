"""Says which kernel the test host runs: when a playbook starts and with every failure.

The kernel has no pinned version, so a result means nothing without it. Enabled by
tests/molecule/Makefile.
"""

import os

from ansible.plugins.callback import CallbackBase

DOCUMENTATION = """
name: test_kernel
type: aggregate
short_description: Names the test host's kernel at the start and with every failure
description: Prints the environment variable K8SLAB_KERNEL_RELEASE.
requirements: []
"""


class CallbackModule(CallbackBase):
    CALLBACK_VERSION = 2.0
    CALLBACK_TYPE = "aggregate"
    CALLBACK_NAME = "test_kernel"
    CALLBACK_NEEDS_ENABLED = True

    def _say(self, what, color=None):
        self._display.display(f"{what} kernel {os.environ.get('K8SLAB_KERNEL_RELEASE') or 'unknown'}", color=color)

    def v2_playbook_on_start(self, playbook):
        self._say("TEST HOST:")

    def v2_runner_on_failed(self, result, ignore_errors=False):
        if not ignore_errors:
            self._say("FAILED ON", "red")

    def v2_runner_on_unreachable(self, result):
        self._say("UNREACHABLE ON", "red")
