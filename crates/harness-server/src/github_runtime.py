"""Fixed GitHub sign-in operations, run as the sandbox's unprivileged user.

Only public identity and the short-lived device code are returned to Burrow.
The CLI owns its credentials; each account has an independent configuration.
"""
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import uuid

ROOT = Path('/workspace/.burrow/github')
TMUX = ['tmux', '-L', 'harness-providers']


def run(args, env=None, timeout=20):
    return subprocess.run(args, env=env, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=timeout)


def login_screen(screen):
    # Never expose the CLI's raw output: it can contain credential diagnostics.
    code = re.search(r'\b[A-Z0-9]{4}-[A-Z0-9]{4}\b', screen)
    return {'code': code.group(0) if code else None,
            'url': 'https://github.com/login/device',
            'finished': '__BURROW_GITHUB_EXIT_' in screen,
            'success': '__BURROW_GITHUB_EXIT_0__' in screen}


def perform(data):
    account = str(uuid.UUID(data['id']))
    action = data['action']
    folder = ROOT / account
    session = 'harness-github-' + account
    if action == 'remove':
        run(TMUX + ['kill-session', '-t', session])
        # No path from the caller can escape this one UUID-named account.
        if folder.is_symlink():
            folder.unlink()
        elif folder.exists():
            shutil.rmtree(folder)
        return {'removed': True}
    if not shutil.which('gh') or not shutil.which('tmux'):
        return {'installed': False, 'signed_in': False,
                'error': 'GitHub CLI and tmux must be installed in this workspace.'}
    env = dict(os.environ, GH_CONFIG_DIR=str(folder), GH_HOST='github.com',
               GH_TOKEN='', GITHUB_TOKEN='', GH_ENTERPRISE_TOKEN='',
               GITHUB_ENTERPRISE_TOKEN='', GH_PROMPT_DISABLED='1',
               GH_NO_UPDATE_NOTIFIER='1', BROWSER='true')
    os.umask(0o077)
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    folder.mkdir(mode=0o700, exist_ok=True)
    if folder.is_symlink():
        raise ValueError('Account directory is not a regular directory')
    if action == 'repos':
        page = data.get('page', 1)
        if type(page) is not int or not 1 <= page <= 100:
            raise ValueError('Invalid page')
        response = run(['gh', 'api', f'user/repos?per_page=100&page={page}&sort=full_name',
                        '--jq', '[.[] | {name: .full_name, private: .private}]'], env)
        if response.returncode:
            return {'error': 'Could not list repositories. Reconnect this account or check workspace internet access.'}
        return {'data': json.loads(response.stdout)}
    if action in ('repo', 'clone'):
        repo = data.get('repository', '')
        if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}', repo) or repo.split('/')[-1] in ('.', '..'):
            raise ValueError('Invalid repository')
        response = run(['gh', 'api', f'repos/{repo}', '--jq', '{name: .full_name}'], env)
        if response.returncode:
            return {'error': 'This account cannot access that repository. Check its GitHub permissions.'}
        if action == 'repo':
            return json.loads(response.stdout)
        root = Path(data['root'])
        # The server supplies the owned project root, never a browser path.
        if root.parent != Path('/workspace/projects') or root.is_symlink():
            raise ValueError('Invalid project folder')
        uuid.UUID(root.name)
        root.mkdir(parents=True, exist_ok=True)
        if any(root.iterdir()):
            return {'error': 'This project folder already contains files. Use an empty project to clone a repository; existing files were kept.'}
        response = subprocess.run(['git', '-c', 'credential.https://github.com.helper=',
                                   '-c', 'credential.https://github.com.helper=!gh auth git-credential',
                                   'clone', '--', f'https://github.com/{repo}.git', '.'],
                                  cwd=root, env=env, stdin=subprocess.DEVNULL,
                                  capture_output=True, text=True, timeout=150)
        return {'cloned': True} if response.returncode == 0 else {'error': 'Clone did not finish. Check repository access, workspace connectivity, and the project folder before retrying.'}
    if action == 'login':
        run(TMUX + ['kill-session', '-t', session])
        # Set the environment inside the session: an existing tmux server may
        # have inherited another account's settings or an old egress proxy.
        keys = ['GH_CONFIG_DIR', 'GH_HOST', 'GH_TOKEN', 'GITHUB_TOKEN',
                'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN',
                'GH_PROMPT_DISABLED', 'GH_NO_UPDATE_NOTIFIER', 'BROWSER',
                'HTTP_PROXY', 'HTTPS_PROXY', 'http_proxy', 'https_proxy',
                'NO_PROXY', 'no_proxy', 'SSL_CERT_FILE', 'SSL_CERT_DIR']
        exports = ' '.join(shlex.quote(k + '=' + env.get(k, '')) for k in keys)
        command = (f'umask 077; env {exports} timeout 900 gh auth login '
                   '--hostname github.com --git-protocol https --web '
                   '--insecure-storage < /dev/null; '
                   'printf "\\n__BURROW_GITHUB_EXIT_%s__\\n" "$?"; sleep 60')
        result = run(TMUX + ['new-session', '-d', '-x', '180', '-y', '40',
                             '-s', session, command], env)
        if result.returncode:
            raise RuntimeError('Could not start GitHub sign-in. Try again.')
    elif action == 'cancel':
        run(TMUX + ['kill-session', '-t', session])
    elif action != 'status':
        raise ValueError('Unknown GitHub action')
    screen = run(TMUX + ['capture-pane', '-p', '-J', '-S', '-80', '-t', session])
    pairing = login_screen(screen.stdout) if screen.returncode == 0 else None
    if pairing and not pairing['finished']:
        return {'installed': True, 'signed_in': False, 'pairing': pairing}
    if (folder / 'hosts.yml').is_file():
        response = run(['gh', 'api', 'user', '--jq', '{login: .login, id: .id}'], env)
        if response.returncode == 0:
            identity = json.loads(response.stdout)
            login = identity.get('login', '')
            user_id = identity.get('id')
            if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]{0,38}', login) or type(user_id) is not int or user_id <= 0:
                raise RuntimeError('GitHub returned an invalid identity')
            if pairing:
                run(TMUX + ['kill-session', '-t', session])
            return {'installed': True, 'signed_in': True, 'login': login, 'github_id': user_id}
        return {'installed': True, 'signed_in': False,
                'error': 'Could not verify this GitHub sign-in. Check workspace internet access or reconnect.'}
    return {'installed': True, 'signed_in': False,
            'error': 'Sign-in ended without connecting. Try again.' if pairing else None}


if __name__ == '__main__':
    try:
        print(json.dumps(perform(json.load(sys.stdin))))
    except (ValueError, RuntimeError, OSError, subprocess.TimeoutExpired):
        # Never echo subprocess output, environment values, or credential files.
        print(json.dumps({'error': 'GitHub setup could not finish. Check workspace connectivity and try again.'}))
        sys.exit(1)
