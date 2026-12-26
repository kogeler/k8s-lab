"""The installed k8s-lab-pool with settings of its own: the host's pool stays out of it."""

import importlib.machinery
import importlib.util
import pathlib
import sys

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("pool", "/usr/local/sbin/k8s-lab-pool")
tool = importlib.util.module_from_spec(importlib.util.spec_from_loader("pool", loader))
loader.exec_module(tool)
tool.CONFIG = pathlib.Path("/run/k8slab-pool-test/pool.json")
tool.INTERVAL = 1
tool.main()
