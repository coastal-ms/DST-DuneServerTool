"""Staging for tests that import the Atlas server from an isolated runtime."""
from pathlib import Path
import shutil

def stage_server(source: Path, runtime: Path):
    for name in ('server.py', 'inspect-reflection.py', 'remote.ps1', 'bounded-memory.py'):
        shutil.copyfile(source / name, runtime / name)
