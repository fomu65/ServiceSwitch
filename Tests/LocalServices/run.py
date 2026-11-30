"""Loopback-only integration fixtures for ServiceSwitch. No account credentials."""
import argparse
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
import getpass
import json
import os
import re
from pathlib import Path
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from urllib.parse import unquote, urlparse
from uuid import uuid4


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def available(*commands):
    return all(shutil.which(command) for command in commands)


def local_docker():
    host = os.environ.get("DOCKER_HOST")
    if not host or os.environ.get("DOCKER_CONTEXT"):
        context = subprocess.run(
            ["docker", "context", "inspect", "--format", "{{.Endpoints.docker.Host}}"],
            capture_output=True, text=True, timeout=10,
        )
        if context.returncode:
            return False
        host = context.stdout.strip()
    return host.startswith("unix://") and subprocess.run(
        ["docker", "info"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15
    ).returncode == 0


@contextmanager
def process(*args, log=None):
    with subprocess.Popen(args, stdout=log, stderr=log) as child:
        try:
            yield child
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()


def wait_port(port, child):
    for _ in range(50):
        if child.poll() is not None:
            raise RuntimeError(f"Fixture exited with {child.returncode}")
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                return
        except OSError:
            time.sleep(0.1)
    raise RuntimeError(f"Fixture did not open loopback port {port}")


class Suite:
    def __init__(self, executable, root):
        self.executable = executable
        self.root = root.resolve()
        self.token = "ServiceSwitch integration fixture"
        self.run_id = "serviceswitch-" + uuid4().hex[:10]
        self.context = "kind-" + self.run_id
        self.site = self.root / "site"
        self.site.mkdir()
        (self.site / "index.html").write_text(self.token, encoding="utf-8")

    def probe(self, name, port=None, folder=None, expected=None, env=None, **scenario):
        payload = {
            "name": name,
            "folder": str(folder or self.site),
            "url": f"http://127.0.0.1:{port}/" if port is not None else None,
            "expected": expected or self.token,
            **scenario,
        }
        run(self.executable, input=json.dumps(payload), text=True, timeout=120, env=env)

    def python(self):
        port = free_port()
        self.probe("Python Static File Server", port, template="static", values={"local": str(port)})

    def custom(self):
        port = free_port()
        self.probe("Custom Command", port,
                   command=f"{shlex.quote(sys.executable)} -m http.server {port} --bind 127.0.0.1")

    def javascript(self):
        if not available("node", "npm"):
            return "requires Node.js and npm"
        port = free_port()
        (self.site / "package.json").write_text('{"scripts":{"dev":"node server.cjs"}}', encoding="utf-8")
        (self.site / "server.cjs").write_text(
            f"require('node:http').createServer((req,res) => res.end({json.dumps(self.token)}))"
            f".listen({port}, '127.0.0.1');\n", encoding="utf-8")
        self.probe("JavaScript Development Server", port, template="javascript",
                   values={"manager": "npm", "script": "dev"})
        return None

    def ssh(self):
        if not available("ssh-keygen", "ssh", "/usr/sbin/sshd"):
            return "requires OpenSSH client and server"
        ssh_dir = self.root / "ssh"
        ssh_dir.mkdir(mode=0o700)
        for name in ("host", "client"):
            run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", ssh_dir / name)
        ssh_port = free_port()
        http_port = free_port()
        config = ssh_dir / "sshd_config"
        config.write_text(
            f"ListenAddress 127.0.0.1\nPort {ssh_port}\nHostKey {ssh_dir}/host\n"
            f"AuthorizedKeysFile {ssh_dir}/client.pub\nPidFile {ssh_dir}/sshd.pid\n"
            "StrictModes no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nUsePAM no\n",
            encoding="utf-8",
        )
        key_type, key_value, *_ = (ssh_dir / "host.pub").read_text().split()
        known_hosts = ssh_dir / "known_hosts"
        known_hosts.write_text(f"[127.0.0.1]:{ssh_port} {key_type} {key_value}\n", encoding="utf-8")
        client_config = ssh_dir / "ssh_config"
        config_port = free_port()
        client_config.write_text(
            f"Host fixture fixture-forward\n  HostName 127.0.0.1\n  Port {ssh_port}\n"
            f"  User {getpass.getuser()}\n  IdentityFile {ssh_dir}/client\n"
            f"  UserKnownHostsFile {known_hosts}\n  IdentitiesOnly yes\n  StrictHostKeyChecking yes\n"
            f"Host fixture-forward\n  LocalForward 127.0.0.1:{config_port} 127.0.0.1:{http_port}\n",
            encoding="utf-8",
        )
        with (ssh_dir / "fixture.log").open("w+") as log:
            try:
                with process("/usr/sbin/sshd", "-D", "-e", "-f", config, log=log) as sshd, \
                     process(sys.executable, "-m", "http.server", str(http_port), "--bind", "127.0.0.1",
                             "--directory", self.site, log=log) as http:
                    wait_port(ssh_port, sshd)
                    wait_port(http_port, http)
                    local = free_port()
                    self.probe("SSH Local Tunnel", local, template="ssh-local", sshConfig=str(client_config),
                               values={"host": "fixture", "destination": "127.0.0.1",
                                       "local": str(local), "remote": str(http_port)})
                    self.probe("SSH from Config", config_port, template="ssh-config", sshConfig=str(client_config),
                               values={"host": "fixture-forward"})
            except Exception:
                log.seek(0)
                print(log.read()[-4000:], file=sys.stderr)
                raise
        return None

    def cloudflare(self):
        binary = shutil.which("cloudflared")
        if not binary:
            return "requires cloudflared"
        port = free_port()
        config = self.root / "cloudflared.yml"
        config.write_text("{}\n", encoding="utf-8")
        with process(sys.executable, "-m", "http.server", str(port), "--bind", "127.0.0.1",
                     "--directory", self.site, log=subprocess.DEVNULL) as http:
            wait_port(port, http)
            command = f"{shlex.quote(binary)} tunnel --no-autoupdate --config {shlex.quote(str(config))} --url http://127.0.0.1:{port}"
            self.probe("Cloudflare Quick Tunnel", command=command, quickTunnel=True, timeout=75)
        return None

    def neon(self):
        project = os.environ.get("SERVICESWITCH_NEON_PROJECT_ID")
        psql = shutil.which("psql")
        if not project or not psql or not available("neonctl"):
            return "requires SERVICESWITCH_NEON_PROJECT_ID, an authenticated neonctl, and psql"
        branch = self.run_id
        expires = (datetime.now(timezone.utc) + timedelta(hours=1)).isoformat(timespec="seconds")
        cli = ["neonctl", "--no-analytics", "--no-color", "--project-id", project]

        def neon_command(*args):
            return run(*cli, *args, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=35).stdout

        try:
            neon_command("branches", "create", "--name", branch, "--schema-only", "--expires-at", expires)
            result = neon_command("connection-string", branch)
            match = re.search(r"postgres(?:ql)?://[^\s]+", result)
            if not match:
                raise RuntimeError("Neon CLI did not return a PostgreSQL connection string")
            uri = urlparse(match.group())
            if not all((uri.hostname, uri.username, uri.password, uri.path.strip("/"))):
                raise RuntimeError("Neon returned incomplete PostgreSQL connection details")
            def pgpass_escape(value):
                return value.replace("\\", "\\\\").replace(":", "\\:")

            port = str(uri.port or 5432)
            database = unquote(uri.path.lstrip("/"))
            username = unquote(uri.username)
            pgpass = self.root / "pgpass"
            with os.fdopen(os.open(pgpass, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as handle:
                handle.write(":".join(map(pgpass_escape, (uri.hostname, port, database, username, unquote(uri.password)))))
                handle.write("\n")
            env = {key: value for key, value in os.environ.items() if not key.startswith("PG")}
            env.update(PGHOST=uri.hostname, PGPORT=port, PGDATABASE=database, PGUSER=username,
                       PGPASSFILE=str(pgpass), PGSSLMODE="verify-full", PGSSLROOTCERT="/etc/ssl/cert.pem", PGCONNECT_TIMEOUT="8",
                       SERVICESWITCH_PSQL=psql)
            check_interval = shlex.quote("SET client_connection_check_interval = '1s'")
            command = f"PGAPPNAME={branch} {shlex.quote(psql)} -Xw -c {check_interval} -c 'SELECT pg_sleep(90)'"
            self.probe("Neon PostgreSQL session", command=command, postgresApplication=branch, timeout=25, env=env)
        finally:
            # Delete only our random branch, including if creation timed out after the API received it.
            try:
                neon_command("branches", "delete", branch)
            except subprocess.SubprocessError as error:
                if not isinstance(error, subprocess.CalledProcessError) or not re.search(
                    r"not found|does not exist", (error.stderr or "") + (error.stdout or ""), re.I
                ):
                    raise RuntimeError(f"Could not confirm deletion of test branch {branch}; it expires at {expires}") from None
        return None

    def compose(self):
        if not available("docker"):
            return "requires Docker CLI, Compose, and a running container engine"
        if not local_docker():
            return "requires a running local Docker engine on a Unix socket"
        compose = ["docker", "compose"]
        if subprocess.run(compose + ["version"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
            return "requires the Docker Compose plugin"
        port = free_port()
        project = self.root / "compose"
        project.mkdir()
        config = project / "compose.yaml"
        config.write_text(
            f"name: {self.run_id}\\nservices:\\n  web:\\n    image: nginx:alpine\\n"
            f'    ports:\\n      - "127.0.0.1:{port}:80"\\n',
            encoding="utf-8",
        )
        try:
            self.probe("Docker Compose", port, folder=project, expected="Welcome to nginx",
                       template="compose", values={"file": str(config)}, timeout=90)
        finally:
            run(*compose, "-f", config, "down", "--volumes", "--remove-orphans", timeout=30)
        return None

    def kubernetes(self):
        if not available("docker", "kind", "kubectl"):
            return "requires Docker, kind, and kubectl"
        if not local_docker():
            return "requires a running local Docker engine on a Unix socket"
        kubeconfig = self.root / "kubeconfig"
        env = {**os.environ, "KUBECONFIG": str(kubeconfig)}
        kubectl = ["kubectl", "--context", self.context]
        try:
            run("kind", "create", "cluster", "--name", self.run_id, "--kubeconfig", kubeconfig,
                "--wait", "120s", timeout=300)
            run(*kubectl, "create", "deployment", "fixture", "--image=nginx:alpine", env=env, timeout=30)
            run(*kubectl, "expose", "deployment", "fixture", "--port=80", env=env, timeout=30)
            run(*kubectl, "rollout", "status", "deployment/fixture", "--timeout=90s", env=env, timeout=100)
            port = free_port()
            self.probe("Kubernetes Port Forward", port, expected="Welcome to nginx", env=env,
                       template="kubernetes", values={"context": self.context, "namespace": "default",
                                                        "workload": "service/fixture", "local": str(port),
                                                        "remote": "80"})
        finally:
            run("kind", "delete", "cluster", "--name", self.run_id, "--kubeconfig", kubeconfig, timeout=60)
        return None


def main():
    local = ("python", "custom", "javascript", "ssh", "compose", "kubernetes")
    names = (*local, "cloudflare", "neon")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("tests", nargs="*", metavar="TEST", help=", ".join(names))
    parser.add_argument("--require-all", action="store_true", help="Fail when a selected case is skipped")
    args = parser.parse_args()
    unknown = set(args.tests) - set(names)
    if unknown:
        parser.error(f"unknown tests: {', '.join(sorted(unknown))}")
    failures = 0
    skipped = 0
    for name in args.tests or local:
        with tempfile.TemporaryDirectory(prefix=f"serviceswitch-{name}-") as directory:
            suite = Suite(args.executable, Path(directory))
            try:
                reason = getattr(suite, name)()
                if reason:
                    print(f"SKIP {name}: {reason}", flush=True)
                    skipped += 1
            except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                print(f"FAIL {name}: {error}", file=sys.stderr, flush=True)
                failures += 1
    return int(bool(failures or (args.require_all and skipped)))


if __name__ == "__main__":
    sys.exit(main())
