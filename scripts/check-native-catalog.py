#!/usr/bin/env python3
"""Read-only scoped-help validation; no runtime actions are executed."""
import os
import re
import shutil
import subprocess
from pathlib import Path

cli = os.environ.get('HARBOR_CONTAINER') or shutil.which('container')
if not cli:
    raise SystemExit('Install Apple Container or set HARBOR_CONTAINER.')
# Plugins (`build`, `builder`, and `cluster`) only load while the services run. Their executables sit in
# <install root>/libexec/container/plugins/<name>/bin/<name> and print their own help, so they are read directly.
plugin_dir = Path(os.environ.get('HARBOR_PLUGINS') or Path(cli).resolve().parents[1] / 'libexec/container/plugins')
plugins = {'build', 'builder', 'cluster'}
source = (Path(__file__).resolve().parents[1] / 'Sources/HarborCore/Native.swift').read_text()
commands = re.findall(r'\.init\("[^"]+", "[^"]+", "([^"]+)"', source)
failures = []
for command in commands:
    words = command.split()
    path = words
    executable = cli
    if path[0] in plugins:
        candidate = plugin_dir / path[0] / 'bin' / path[0]
        if os.access(candidate, os.X_OK):
            executable = str(candidate)
            path = path[1:]
    result = subprocess.run([executable, *path, '--help'], capture_output=True, text=True, timeout=15)
    spelled = ' '.join(words)
    scopes = ['USAGE: container ' + spelled]
    if words[0] in plugins:
        scopes.append('USAGE: ' + spelled)
    if result.returncode or not any(scope in result.stdout for scope in scopes):
        failures.append(command)
        print('FAIL:', command, result.stderr[:180])
print(f'{len(commands) - len(failures)}/{len(commands)} scoped native command help checks passed')
if failures:
    raise SystemExit('Unavailable commands: ' + ', '.join(failures))
