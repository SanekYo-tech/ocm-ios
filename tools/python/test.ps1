# test.ps1 - the tests of the Python engine that run on this machine, through Docker.
#
#   powershell -ExecutionPolicy Bypass -File tools\python\test.ps1            # finder + repack tool
#   powershell -ExecutionPolicy Bypass -File tools\python\test.ps1 -All      # + the fetch scripts
#   powershell -ExecutionPolicy Bypass -File tools\python\test.ps1 -Image python:3.13-slim
#
# 1. tools/python/tests/test_extfinder.py in the python:3.13 container (never -it): a
#    mock of the app bundle is built inside the container, with a real native module of
#    the container's stdlib moved into a framework by repack_wheel.py, and _ocm_extfinder
#    is exercised through child interpreters: imports through the framework path, the
#    failures without it, a zipped stdlib, reload, the import time of 200 unrelated
#    modules. python:3.13-slim has no compiler, so the package-relative extension of the
#    test is skipped there.
# 2. tools/python/tests/test_pip_guard.py in the same container: the interpreter bootstrap is
#    read out of Sources/PythonShim.m and run against the bundled pip, whose command-line
#    install leaves an import guard behind; the next task must import freely again.
# 3. (with -All) tools/python/tests/test-fetch-scripts.ps1 on this machine against a
#    fake release served by a container. Nothing in the repository is modified.
param(
    [switch]$All,
    [string]$Image = "python:3.13"
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"
$tools = $PSScriptRoot

docker info *> $null
if ($LASTEXITCODE -ne 0) { throw "Docker is not running" }

Write-Host "running tools/python/tests in $Image..."
# The repository is mounted read-only too: test_pip_guard reads the interpreter bootstrap out of
# Sources/PythonShim.m and imports the pip that ships in Resources/python.
$repo = Split-Path -Parent (Split-Path -Parent $tools)
# The sandbox lives in the container's own /tmp, not on a bind mount from Windows: a
# zip written through the mount was not always whole when it was read back at once.
# The container's stderr comes back as PowerShell error records unless it is merged
# inside the container; unittest writes its progress to stderr.
docker run --rm -e OCM_TEST_ROOT=/tmp/ocm-tests -e OCM_REPO=/repo -e PYTHONDONTWRITEBYTECODE=1 `
    -v "${tools}:/tp:ro" -v "${repo}:/repo:ro" $Image bash -c "python -m unittest discover -s /tp/tests -p 'test_*.py' -v 2>&1"
if ($LASTEXITCODE -ne 0) { throw "the tests in $Image failed" }

if ($All) {
    & (Join-Path $tools "tests\test-fetch-scripts.ps1")
}
