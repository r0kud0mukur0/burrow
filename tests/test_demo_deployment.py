"""Exercise the host script with fake Docker/curl; never contact a deployment."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SHA = 'a' * 40


class DeployTest(unittest.TestCase):
    def run_script(self, command, healthy=True, revision=SHA):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            config = root / 'config'
            config.write_text(f'DEMO_COMPOSE_DIR={root}\nDEMO_HEALTH_URL=https://demo.invalid/healthz\n')
            script = (ROOT / 'deploy/digitalocean/deploy-from-github.sh').read_text()
            script = script.replace('export PATH=/usr/sbin:/usr/bin:/sbin:/bin', f'export PATH={root}:/usr/bin:/bin')
            for source, target in [('/etc/burrow-demo-deploy.conf', str(config)), ('/var/lock/burrow-demo-deploy.lock', str(root / 'lock')), ('/var/backups/burrow-demo', str(root / 'backup')), ('/var/lib/burrow-demo-revision', str(root / 'revision'))]:
                script = script.replace(source, target)
            (root / 'deploy').write_text(script)
            fake = '''#!/bin/bash
echo "$*" >> "$LOG"
case "$*" in
  load) cat >/dev/null;;
  *"org.opencontainers.image.revision"*) echo "$IMAGE_REVISION";;
  "image inspect"*) echo sha256:new;;
  "inspect"*) echo sha256:old;;
  *"ps -q harness") echo container;;
  *"SELECT count"*) echo 0;;
  *"pg_dump"*) echo database-backup;;
esac
'''
            for name, text in [('docker', fake), ('gzip', '#!/bin/sh\ncat\n'), ('sleep', '#!/bin/sh\nexit 0\n'), ('curl', f'#!/bin/sh\nexit {0 if healthy else 1}\n')]:
                (root / name).write_text(text)
                (root / name).chmod(0o755)
            result = subprocess.run(['bash', str(root / 'deploy')], input=b'image', capture_output=True, env={**os.environ, 'SSH_ORIGINAL_COMMAND': command, 'LOG': str(root / 'log'), 'IMAGE_REVISION': revision})
            log = (root / 'log').read_text() if (root / 'log').exists() else ''
            return result.returncode, log, (root / 'revision').exists()

    def test_success_backs_up_and_restarts_only_api(self):
        code, log, saved = self.run_script('deploy ' + SHA)
        self.assertEqual(code, 0)
        self.assertTrue(saved)
        self.assertIn('pg_dump', log)
        self.assertIn('--no-build --no-deps --force-recreate harness', log)
        self.assertLess(log.index('pg_dump'), log.index('up -d'))

    def test_failure_restores_previous_image(self):
        code, log, saved = self.run_script('deploy ' + SHA, healthy=False)
        self.assertNotEqual(code, 0)
        self.assertFalse(saved)
        self.assertIn('tag sha256:old ai-harness:latest', log)

    def test_wrong_image_and_arbitrary_ssh_commands_are_rejected(self):
        code, log, _ = self.run_script('deploy ' + SHA, revision='b' * 40)
        self.assertNotEqual(code, 0)
        self.assertNotIn('up -d', log)
        for command in ['bash', 'deploy main', 'deploy ' + SHA + '; id']:
            code, log, _ = self.run_script(command)
            self.assertEqual(code, 2)
            self.assertEqual(log, '')


if __name__ == '__main__':
    unittest.main()
