"""Static contract checks; actual installation needs a Linux Docker/Umbrel test."""
from pathlib import Path
import re
import unittest
import yaml

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "public/burrow-chat"
if not PACKAGE.exists():
    PACKAGE = ROOT / "burrow-chat"


class UmbrelPackage(unittest.TestCase):
    def test_only_trusted_gateway_has_host_authority(self):
        services = yaml.safe_load((PACKAGE / "docker-compose.yml").read_text())["services"]
        self.assertEqual(services["app_proxy"]["environment"]["APP_HOST"], "burrow-chat_server_1")
        for name, service in services.items():
            self.assertNotIn("build", service)
            self.assertFalse(service.get("privileged", False))
            volumes = service.get("volumes", [])
            socket = any("docker.sock" in mount for mount in volumes)
            self.assertEqual(socket, name == "gateway", name)
        self.assertEqual(services["server"]["user"], "1000:1000")
        self.assertEqual(services["server"]["ports"], ["127.0.0.1:3128:3128"])
        self.assertNotIn("ports", services["postgres"])
        self.assertIn("--if-empty", services["bootstrap"]["command"])
        self.assertEqual(services["bootstrap"]["environment"]["HARNESS_ADMIN_PASSWORD"], "${APP_PASSWORD}")

    def test_manifest_and_persistence_are_honest(self):
        manifest = yaml.safe_load((PACKAGE / "umbrel-app.yml").read_text())
        self.assertEqual(manifest["id"], PACKAGE.name)
        self.assertTrue(manifest["deterministicPassword"])
        self.assertNotIn("storage", manifest)  # external workspace volumes do not move
        self.assertIn("host-level authority", manifest["description"])
        self.assertIn("Intel/AMD only", manifest["description"])
        hook = (PACKAGE / "hooks/pre-start").read_text()
        self.assertIn("hard_requirement", (PACKAGE / "hooks/workspace-policy.yaml").read_text())
        self.assertIn("if [[ ! -d", hook)
        self.assertNotIn("rm -rf", hook)
        self.assertNotIn("docker system prune", hook)
        self.assertEqual((PACKAGE / "hooks/workspace-policy.yaml").read_bytes(),
                         (ROOT / "deploy/portable/workspace-policy.yaml").read_bytes())
        for directory in ["app", "client", "keys", "config", "postgres", "gateway-state"]:
            self.assertTrue((PACKAGE / "data" / directory / ".gitkeep").exists())

    def test_no_secrets_or_moving_latest_images(self):
        text = (PACKAGE / "docker-compose.yml").read_text()
        self.assertNotIn(":latest", text)
        for image in re.findall(r"image:\s*(\S+)", text):
            self.assertRegex(image, r":(?:pg17|0\.1\.11|umbrel-[0-9]+)@sha256:[a-f0-9]{64}$")
        hook = (PACKAGE / "hooks/pre-start").read_text()
        self.assertRegex(hook, r"workspace_image=ghcr\.io/[^\s]+@sha256:[a-f0-9]{64}\n")
        self.assertNotIn("PROXY_AUTH_ADD", text)


if __name__ == "__main__":
    unittest.main()
