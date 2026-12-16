"""Dependency-free static artifact and deployment boundary checks."""

import importlib.util
import tempfile
import unittest
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("compatibility", ROOT / "deploy/waitlist/check_compatibility.py")
compatibility = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compatibility)


class Resources(HTMLParser):
    def __init__(self):
        super().__init__()
        self.resources = []

    def handle_starttag(self, tag, attributes):
        attributes = dict(attributes)
        if tag in {"script", "img"}:
            self.resources.append(attributes.get("src", ""))
        if tag == "link" and attributes.get("rel") in {"stylesheet", "icon"}:
            self.resources.append(attributes.get("href", ""))


class WaitlistTests(unittest.TestCase):
    def test_static_release_is_self_contained_and_has_no_symlinks_or_secret_files(self):
        site = ROOT / "waitlist"
        for name in ("index.html", "style.css", "script.js", "assets/wordmark.svg", "assets/icon.svg"):
            self.assertTrue((site / name).is_file(), name)
        allowed = {".html", ".css", ".js", ".svg", ".png", ".jpg", ".jpeg", ".webp", ".ico", ".woff2"}
        for path in site.rglob("*"):
            self.assertFalse(path.is_symlink(), str(path))
            if path.is_file():
                self.assertFalse(any(part.startswith(".") for part in path.relative_to(site).parts), str(path))
                self.assertIn(path.suffix, allowed, str(path))
        page = Resources()
        page.feed((site / "index.html").read_text())
        for resource in page.resources:
            self.assertTrue(resource.startswith("./"), resource)
            self.assertTrue((site / resource).resolve().is_relative_to(site.resolve()))
            self.assertTrue((site / resource).is_file(), resource)

    def test_persistent_contract_is_present_and_missing_contract_fails_closed(self):
        compatibility.check(ROOT)
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "deploy/dev").mkdir(parents=True)
            (root / "deploy/dev/Caddyfile").write_text("dev.dailycommit.co.za {\n reverse_proxy app:80\n}\n")
            (root / "docker-compose.dev.yml").write_text("services: {}\n")
            with self.assertRaisesRegex(ValueError, "future dev deployment"):
                compatibility.check(root)
            (root / "deploy/dev/Caddyfile").write_text(compatibility.IMPORT)
            with self.assertRaisesRegex(ValueError, "persistent waitlist support"):
                compatibility.check(root)

    def test_workflow_only_pushes_waitlist_and_reuses_verified_ssh(self):
        workflow = (ROOT / ".github/workflows/deploy-waitlist.yml").read_text()
        self.assertIn("branches: [waitlist]", workflow)
        for trigger in ("workflow_dispatch:", "pull_request:", "schedule:"):
            self.assertNotIn(trigger, workflow)
        for required in ("StrictHostKeyChecking=yes", "VM_KNOWN_HOSTS", "check_compatibility.py .dev-contract", "ref: dailycommit-dev"):
            self.assertIn(required, workflow)
        for forbidden in ("DEV_ENV_JSON", "GHCR_TOKEN", "docker/build-push-action", "npm ", "yarn "):
            self.assertNotIn(forbidden, workflow)

    def test_static_deployment_has_no_container_restart_or_database_operations(self):
        script = (ROOT / "deploy/waitlist/deploy.sh").read_text()
        for required in ('exec 9>"$DEV/.deploy.lock"', "caddy validate", "caddy reload", "restore_on_failure"):
            self.assertIn(required, script)
        for forbidden in ("compose up", "compose down", "docker restart", "docker stop", "docker rm", "pg_dump", "psql", "alembic"):
            self.assertNotIn(forbidden, "\n".join(line for line in script.splitlines() if not line.startswith("#")))
        fragment = (ROOT / "deploy/waitlist/waitlist.caddy").read_text()
        self.assertIn("dailycommit.co.za, www.dailycommit.co.za", fragment)
        self.assertIn("/srv/waitlist/current", fragment)
        self.assertNotIn("reverse_proxy", fragment)


if __name__ == "__main__":
    unittest.main()
